# Android to iOS parity

How the iOS app matches the Android app in `nyx-android`, feature by feature, and where iOS
differs and why. Calls are implemented on iOS (`NyxCallCore`, `NyxCall`) but are not mapped row by row here: the
test audit lists Android's call tests as not portable.

## Status against the shipped facts (2026-12-11)

The tables below are the detail. In short, as of 2026-12-11 every user-visible feature of the Android app has an iOS
counterpart in code except where noted. The iOS app is in the App Store.

- Same on both: messaging, groups, attachments and voice notes, backup and phone-to-phone transfer, the 6-digit PIN
  with biometrics and the duress PIN, whistles over Tor, the three privacy levels (Standard, Tor for all chats,
  Maximum with mailboxes and the wake log in `NyxWake`), 1:1 calls (`NyxCall`, CallKit, LiveKit WebRTC), one-time
  word codes, the post-quantum ratchet through Navia, reactions, edits, timers, view-once, hidden chats, themes and
  13 languages.
- Store billing and the paywall are built on both (Play Billing on Android, StoreKit 2 in `NyxPay/StoreKitBilling.swift`
  on iOS) and have not been tried against a real store.
- Differs by platform: push is FCM or UnifiedPush on Android and APNs on iOS, and the server's APNs sender needs the Apple team's
  APNs key, which is not set up yet; the app-switcher cover replaces `FLAG_SECURE`; a scheduled message goes only while the app runs on iOS.
- Open on iOS: Tor on a device, resend of an unconfirmed whistle open, and the checks listed
  under "Before launch".

## Features

One row per feature area. "Android tests" names the Android test classes of the area; "iOS tests"
names their ports.

| # | Feature | iOS modules | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| F0 | Design tokens: colours in a dark and a light palette, dimensions, text styles, the Material 3 colour scheme, fonts; the choice of Dark, Light or System at setup and in Settings (see Platform differences, Light mode) | NyxDesignSystem, NyxDomain, NyxBackup, FeatureOnboarding, FeatureSettings, NyxAppCore | Done | NyxColorsTest, NoLiteralColorsTest, ThemeApplicationTest, SplashColoursTest, ThemeModeTest, ThemeModeStoreTest, ThemeModeUseCasesTest, ThemeModeBackupTest, AppearanceSetupScreenTest, ThemeChoiceCardsUiTest, AppearanceStringsTest, OwnMessageColoursTest | TokenParityTests, NyxPaletteTests, NoLiteralColorsTests, ThemeApplicationTests, LaunchScreenTests, ThemeModeTests, BackupPrefsTests, AppearanceSetupScreenTests, AppearanceViewModelTests, AppearanceStringsTests, OwnMessageColoursTests |
| F0.1 | Design system components: the shared composables of `ui/components` (see Components) | NyxDesignSystem | Done | PinIndicatorsTest, OrgInitialsTest | PinIndicatorsTests, PinKeyboardTests, HighlightMatcherTests, AvatarInitialsTests, OrgInitialsTests, BadgeCountTests, ScrollbarGeometryTests, ColorCopyTests, ComponentTextStyleTests, MaterialIconTests, ComponentModelTests, RemoteImageLoaderTests, VectorPathTests, EdgeToEdgeTests, ModalBlurTests, LocalAuthenticationBiometricsDeviceTests, ChatItemModelConversationTests, ChatsComponentModelTests, PeopleSearchResultTests, MessageSearchResultItemTests, StrokedDrawableTests, ComposeLineBoxTests, CreateGroupModalTests, NyxTestTagsTests, PinKeypadMetricsTests, PinKeypadLayoutTests, ComposeLayoutTests, ChatMenuMuteUiTests, ChatMenuSearchUiTests |
| F1 | Onboarding and identity | FeatureOnboarding, NyxData, NyxDomain | Done: the onboarding use cases (see Domain); the user, onboarding and avatar repositories (see Data); the onboarding screens, their view models and the view model base (see Screens); the start destination and the navigation between them, in NyxAppCore (see Composition root) | CompleteOnboardingUseCaseTest, GetStartDestinationUseCaseTest, SaveUserProfileUseCaseTest, UserRepositoryImplTest, AvatarRepositoryImplTest, GenerateAvatarUseCaseTest, WelcomeViewModelTest, WelcomeViewModelSetupTest, PinSetupViewModelTest, BiometricsViewModelTest, AboutYouViewModelTest, TermsAndConditionsViewModelTest, NavigationViewModelTest, NavigationTest (androidTest); the `toAppError` tests of ErrorMessageConverterTest | CompleteOnboardingUseCaseTests, GetStartDestinationUseCaseTests, SaveUserProfileUseCaseTests, UserRepositoryImplTests, OnboardingRepositoryImplTests, AvatarRepositoryImplTests, GenerateAvatarUseCaseTests, WelcomeViewModelTests, WelcomeViewModelSetupTests, WelcomeViewModelAppearTests, LanguageSelectionModalTests, WelcomeLayoutTests, CarouselAutoScrollTests, PinSetupViewModelTests, PinSetupContentTests, BiometricsViewModelTests, BiometricsScreenModelTests, OnboardingArtworkTests, AboutYouViewModelTests, AboutYouContentTests, TermsAndConditionsViewModelTests, BaseViewModelTests, ViewModelEventsTests, ValidationRulesTests, KotlinTextTests, NavigationViewModelTests, NavigationTests, PinSetupLayoutTests, OnboardingSpacingTests |
| F2 | Lock and auth | FeatureLock, NyxSecurity, NyxDomain | Done: the key vault, the key gate and the biometric key store (see Keys); the PIN, biometrics, the integrity checks and the app lock policy (see Security); the authentication state and the auth use cases (see Domain); the login screen, the security warning, the privacy cover and the app lock observer (see Screens); their wiring into the app, the lock's navigation and the restore after process death, in NyxAppCore (see Composition root) | DatabaseEncryptionHelperTest, KeyGateTest, KeyVaultFileTest, PinKekTest, KeyVaultTest, KeyVaultCommitTest, SessionOpenHelperTest, SessionOpenHelperRoomTest, DaoFlowEndOnLockTest, BiometricKeyWrapDeviceTest, KeyVaultTimingProbeDeviceTest, SessionOpenHelperDeviceTest, UnkeyedPinHashTest, AndroidKeystorePinMacKeyTest, AndroidKeystorePinMacKeyDeviceTest, PinAttemptManagerTest, StoredPinAttemptInfoTest, SecurityRepositoryImplTest, DeviceIntegrityRepositoryImplTest, AppLockTimeoutTest, AppLockPolicyTest, AcknowledgeDeviceIntegrityRiskUseCaseTest, ChangePinUseCaseTest, CheckDeviceIntegrityUseCaseTest, ObserveDeviceIntegrityUseCaseTest, AuthenticationStateManagerTest, ClearExpiredLockoutUseCaseTest, EnableBiometricsUseCaseTest, GetPinAttemptInfoUseCaseTest, SetupPinUseCaseTest, ValidatePinUseCaseTest, LogInViewModelTest, AppViewModelTest, AppLockObserverTest, AppLockDeadlineTest (all but two; see Screens), NavigationEventTest, KeyFreeProcessStartTest, ProcessDeathRestoreTest, MainActivityRestoreWiringTest | KeyGateTests, UnwrappedKeysTests, KeyVaultFileTests, PinKekTests, KekEndToEndTests, NaviaArgon2KdfTests, KeyVaultTests, KeyVaultCommitTests, KeyVaultProtectionTests, BiometricVaultImplTests, KeychainBiometricKeyStoreTests, NyxDatabaseLockTests, DaoFlowEndOnLockTests, SecureEnclaveWrapperTests, KeychainStoreTests, SecurePreferencesTests, SecurityPreferencesTests, InstallResetTests, EntitlementsTests, UnkeyedPinHashTests, SecureEnclavePinKeyTests, PinAttemptManagerTests, StoredPinAttemptInfoTests, SecurityRepositoryImplTests, DeviceIntegrityRepositoryImplTests, JailbreakDetectorTests, AppIntegrityCheckerTests, SecurityManagerTests, BiometricsRepositoryImplTests, AppLockTimeoutTests, AppLockPolicyTests, SecurityUseCaseTests, AuthenticationStateManagerTests (see Authentication state below), ClearExpiredLockoutUseCaseTests, EnableBiometricsUseCaseTests, GetPinAttemptInfoUseCaseTests, SetupPinUseCaseTests, ValidatePinUseCaseTests, AuthPassThroughUseCaseTests, LogInViewModelTests, LoginViewTests, SecurityWarningViewModelTests, SecurityWarningContentTests, PrivacyCoverTests, AppLockObserverTests, AppLockDeadlineTests, NavigationEventTests, KeyFreeProcessStartTests, ProcessDeathRestoreTests, MainActivityRestoreWiringTests, FileAppLockBackgroundStoreTests, ProcessAppLockLifecycleTests, LoginLayoutTests, AppRootBlurTests |
| F3 | Contacts and invitations | FeatureContacts, NyxData, NyxDomain, NyxDesignSystem | Done: the contact and recent contact repositories (see Data); the QR use cases, the QR error provider and the invite QR payload (see Domain); the New Contact screen with its Scan code and Generate code tabs (see Screens); the contact filter button and the two invitation modals (see Components); the app-wide modal host that shows the modals, the QR error banner and the navigation to and from the screen, in NyxAppCore (see Composition root) | ContactRepositoryImplTest, CheckCameraHardwareUseCaseTest, GetCameraPermissionStateUseCaseTest, ValidateConnectionCodeUseCaseTest (all but one; see Domain), NewContactViewModelTest, QrGenerateViewModelTest, QrScanViewModelTest (all but three; see Screens), GlobalModalManagerTest | ContactRepositoryImplTests, RecentContactsRepositoryImplTests, KotlinTextTests, CheckCameraHardwareUseCaseTests, GetCameraPermissionStateUseCaseTests, ValidateConnectionCodeUseCaseTests, QrScanningUseCasesTests, InviteQrPayloadTests, QrErrorProviderImplTests, GenerateInviteQrCodeUseCaseConformanceTests, JSONObjectGetStringTests, NewContactViewModelTests, QrGenerateViewModelTests, QrScanViewModelTests, QrScanSectionTests, QrCameraControllerTests, InvitationModalTests, BaseViewModelTestLogSinkTests, GlobalModalManagerTests, MainScreensTests |
| F4 | 1:1 chat | FeatureChats, FeatureChat, FeatureCamera, FeatureAttachmentViewer, NyxData, NyxDesignSystem | Done: the Chats tab, its view model and the new chat chooser, in FeatureChats, and the components it draws, in NyxDesignSystem; the chat screen, its view model, rows and components, in FeatureChat (see Screens); the attachment tiles, the composer's attachment and voice controls, the attach sheet and its pickers, the voice note player and the export menu, in FeatureChat and NyxDesignSystem (see Screens, Chat attachments); the in-app camera, in FeatureCamera, and the attachment viewer, in FeatureAttachmentViewer (see Screens, Camera and Attachment viewer); the tab's place in the tab bar, the navigation to and from a chat, the new-contact flow and the app-wide host of the create-group sheet, in NyxAppCore (see Composition root); the pickers' staging, the microphone permission, the voice notes' players, the export launcher and the attachment image loader, in NyxAppCore (see Composition root, Attachment wiring); the in-app camera in the chat's camera slot over the device's camera, and the viewer's route, view model and screen, with the app lock closing both, in NyxAppCore (see Composition root, Camera and viewer) | ChatsViewModelTest, ChatListPreviewTest, ChatViewModelTest, ChatViewModelAttachmentsTest, ChatViewModelVoiceNotesTest, ChatViewModelWhistleAttachmentsTest, ChatRowsTest, ChatUiStateTest, WhistleConfirmationTest, ChatSearchTest, AttachmentUiTest, AttachmentPlaybackControllerTest, AttachmentExportControllerTest, AttachmentExportHostTest (all but one; see Screens), MicrophoneRefusalTest (all but one), AttachButtonTest, AttachmentExportUiTest, AttachSheetTest, ExportConfirmationLinesTest, VoiceRecordButtonTest (all but one), WhistleAttachmentUiTest, VideoRecordingControllerTest, MicrophoneAccessTest, PhotoCaptureControlsTest, AttachmentViewerViewModelTest, VoiceBubbleUiTest, PendingVoiceNotePlayerUiTest, AttachmentAlbumUiTest, ChatHazeSourcesTest, MainViewModelTest | ChatsViewModelTests, ChatsViewModelPortTests, ChatsScreenModelTests, ChatListPreviewTests, FeatureDependenciesTests, ChatItemModelConversationTests, ChatsComponentModelTests, PeopleSearchResultTests, MessageSearchResultItemTests, StrokedDrawableTests, ComposeLineBoxTests, CreateGroupModalTests, ChatViewModelTests, ChatViewModelAttachmentsTests, ChatViewModelVoiceNotesTests, ChatViewModelWhistleAttachmentsTests, ChatRowsTests, ChatUiStateTests, WhistleConfirmationTests, ChatSearchTests, ChatViewModelSearchTests, AttachmentUiTests, ChatGlyphTests, AttachmentPlaybackControllerTests, AttachmentExportControllerTests, AttachmentExportHostTests, MicrophoneRefusalTests, AttachmentPickerTests, AttachButtonTests, AttachmentExportUiTests, AttachSheetTests, ExportConfirmationLinesTests, VoiceRecordButtonTests, WhistleAttachmentUiTests, VideoRecordingControllerTests, MicrophoneAccessTests, PhotoCaptureControlsTests, PhotoCaptureModelTests, AVCaptureCameraTests, AttachmentViewerViewModelTests, AttachmentViewerContentTests, VoiceBubbleUiTests, VoiceBubbleLayoutTests, PendingVoiceNotePlayerUiTests, PendingVoiceNotePlayerLayoutTests, SeekTrackGestureTests, AttachmentAlbumUiTests, AlbumGridLayoutTests, PictureFrameLayoutTests, ChatHazeSourcesTests, MainViewModelTests, ChatCameraTests, ScreenLockTests, AttachmentViewerWiringTests, NavigationTests |
| F4.1 | Share to Nyx: images, video, audio, files, text and links from another app into a chosen conversation (`eb08768`) | FeatureChats, FeatureChat, NyxDomain, NyxShareCore, NyxAppCore, `ShareExtension` | Done; the extension runs on the simulator only until the Apple team registers `com.nyx.nyxchat.ShareExtension` (see Before launch) | PendingShareStoreTest, FilterShareTargetsUseCaseTest, ShareTargetViewModelTest, ShareTargetContentUiTest, ShareIntentParserTest, ShareIntakeTest (and the share cases of the invite gate, manifest and chat view model tests, which their own rows hold); see Not ported in the share port | PendingShareStoreTests, FilterShareTargetsUseCaseTests, ShareTargetViewModelTests, ShareTargetScreenModelTests, ShareIntentParserTests, ShareInboxTests, ShareExtensionKeyFreeTests, ChatViewModelAttachmentsTests and ChatViewModelWhistleAttachmentsTests (shared-in cases), ShareTargetGateTests, ShareStackTests, ShareShellTests, StagedShareIntakeTests, InviteScreenGateTests, EntitlementsTests |
| F4.2 | Pictures without cropping, the floating date and the media screen (`0169461`, `f79ee17`) | FeatureChat, NyxDesignSystem, NyxPersistence, NyxData, NyxDomain, NyxAttachments, NyxAppCore | Done (see Media in the chat) | ChatRowsTest, AttachmentUiTest, FloatingDateTest, OutgoingAttachmentRepositoryImplTest, ConversationMediaDaoTest, ConversationMediaRepositoryImplTest, ConversationMediaViewModelTest | MediaFitTests, FloatingDateTests, ChatRowsTests, AttachmentAlbumUiTests, ConversationMediaStoreTests, ConversationMediaRepositoryImplTests, ObserveConversationMediaUseCaseTests, ConversationMediaViewModelTests, ConversationMediaScreenTests, ChatMenuSearchUiTests, ChatViewModelTests, OutgoingAttachmentRepositoryImplTests, NavigationTests, SchemaParityTests |
| F4.3 | Note to self (`5f83481b`) | NyxDomain, NyxData, NyxPersistence, NyxAttachments, NyxBackup, FeatureChats, FeatureChat, NyxDesignSystem, NyxAppCore | Done (see Platform differences, Note to self) | MessageRepositoryImplNoteToSelfTest, ChatItemNoteToSelfTest, TransferRunnerTest, TransferManagerTest, ExportScopeTest | MessageRepositoryImplNoteToSelfTests, ChatsViewModelNoteToSelfTests, TransferRunnerTests, TransferManagerTests |
| F4.4 | Scheduled send (`e0f7913a`) | NyxDomain, NyxData, NyxPersistence, NyxAttachments, NyxBackup, FeatureChat, FeatureSettings, NyxDesignSystem, NyxAppCore, NyxL10n | Done; no alarm, so a message goes only while the app runs (see Platform differences, Scheduled send) | MessageRepositoryImplScheduledTest, ScheduleRulesTest, ScheduleMessageUseCaseTest, ScheduledMessageUseCasesTest, SendDueScheduledMessagesUseCaseTest, ScheduledSendCoordinatorTest, ScheduleTextTest, ScheduledSendViewModelTest, SendAttachmentsUseCaseTest, TransferRunnerTest, TransferManagerTest | MessageRepositoryImplScheduledTests, ScheduleRulesTests, ScheduledMessageUseCasesTests, SendDueScheduledMessagesUseCaseTests, RunScheduledSendUseCaseTests, ScheduleTextTests, ChatViewModelScheduleTests, SendAttachmentsUseCaseTests, TransferRunnerTests, TransferManagerTests, SchemaParityTests |
| F4.5 | Reactions and message edit (`44ef422d`) | NyxCore, NyxDomain, NyxData, NyxPersistence, FeatureChat, NyxL10n, NyxAppCore | Done (see Platform differences, Reactions and edits). One reaction for each member of a chat on a message, set, replaced or taken back from the chips under the bubble or the picker above the action bar of a selected message; the reactors of a message are named in a group by a long press on a chip. Edit is in the same bar, for our own text in an active chat, with the "Edited" mark before the time and no time limit, as on Android. Welcome fits a small phone without a scroll (`35b7ad49`) | ReactionAndEditRulesTest, ReactionAndEditUseCasesTest, ReactionEditFramesSendTest, ControlOutboxReactionEditTest, ControlOutboxRepositoryImplTest, MessageControlRepositoryImplTest, ReactionUiTest, MessageReactionsViewModelTest, ChatViewModelTest, ChatRowsTest, MessageStringsTest, ControlFramesFixtureTest, WelcomeLayoutUiTest | ReactionAndEditRulesTests, ReactionAndEditUseCasesTests, IncomingControlFrameHandlerTests, MessageControlRepositoryImplReactionsAndEditsTests, ControlOutboxReactionsAndEditsTests, MessageStoreReactionTests, ReactionUiTests, MessageReactionsViewModelTests, MessageSelectionRulesTests, ChatViewModelEditTests, ChatRowsTests, ChatHazeSourcesTests, MessageStringsTests, MessageEditBodyTests, ControlFramesFixtureTests, WelcomeLayoutTests, CarouselAutoScrollTests |
| F5 | Groups | FeatureGroups, FeatureChat, NyxData | Done: the group handler and use cases (see Domain); the group repository (see Data); the chat screen's member sheet, leave and remove confirmations and banners, in FeatureChat, and the member picker, in FeatureGroups (see Screens); the group creation modal's host and the navigation to the picker, in NyxAppCore (see Composition root) | IncomingGroupMessageHandlerTest, AcceptGroupInviteUseCaseTest, LeaveGroupUseCaseTest, RetryPendingGroupFramesUseCaseTest, GroupRepositoryImplAdvertiseTest, GroupRepositoryImplCancellationTest, GroupRepositoryImplDuplicateInviteTest, GroupRepositoryImplEndedKeysTest, GroupRepositoryImplHintTest, GroupRepositoryImplInviterTest, GroupRepositoryImplKnownMemberAcceptTest, GroupRepositoryImplLeaveTest, GroupRepositoryImplMembersTest, GroupRepositoryImplOwnLeaveTest, GroupRepositoryImplReinviteTest, GroupRepositoryImplRemoveTest, GroupRepositoryImplRosterOutboxTest, GroupRepositoryImplTwoGroupsTest, LeaveGroupUiTest, RemoveGroupMemberUiTest, GroupMembersViewModelTest, SelectableMemberRowUiTest | IncomingGroupMessageHandlerTests, AcceptGroupInviteUseCaseTests, LeaveGroupUseCaseTests, RetryPendingGroupFramesUseCaseTests, GroupRepositoryImplAdvertiseTests, GroupRepositoryImplCancellationTests, GroupRepositoryImplDuplicateInviteTests, GroupRepositoryImplEndedKeysTests, GroupRepositoryImplHintTests, GroupRepositoryImplInviterTests, GroupRepositoryImplKnownMemberAcceptTests, GroupRepositoryImplLeaveTests, GroupRepositoryImplMembersTests, GroupRepositoryImplOwnLeaveTests, GroupRepositoryImplReinviteTests, GroupRepositoryImplRemoveTests, GroupRepositoryImplRosterOutboxTests, GroupRepositoryImplTwoGroupsTests, GroupRepositoryImplUnstoredDidTests (iOS-only: Platform differences, Group DID of a failed create or accept), LeaveGroupUiTests, RemoveGroupMemberUiTests, GroupMembersViewModelTests, SelectableMemberRowUiTests |
| F6 | Whistles, source side | FeatureWhistles, NyxProtocol, NyxData, NyxDomain | Done: the signed directory (see Directory); the directory cache, fetch and repository and the whistle repository (see Data); the whistle handler and use cases (see Domain); the Whistles tab, the organisation directory, the organisation detail and the start form, with their view models and components (see Screens and Components); the whistle attachment repository (see Data); the navigation between them and into the chat, in NyxAppCore (see Composition root) | JsonCanonicalizerTest, Ed25519VerifierTest, SignedDirectoryVerifierTest, MediatorOriginTest, OrgDirectoryCacheTest, OrgDirectoryDataSourceTest, OrgDirectoryRepositoryImplTest, WhistleRepositoryImplTest, WhistleAttachmentsRepositoryImplTest, IncomingWhistleMessageHandlerTest, OpenWhistleUseCaseTest, WhistlesViewModelTest, StartWhistleViewModelTest, OrgDirectoryViewModelTest, OrgDetailViewModelTest, OrgVerificationTest | JsonCanonicalizerTests, Ed25519VerifierTests, SignedDirectoryVerifierTests, MediatorOriginTests, DirectoryFixtureTests, OrgDirectoryCacheTests, OrgDirectoryDataSourceTests, OrgDirectoryRepositoryImplTests, WhistleRepositoryImplTests, WhistleAttachmentsRepositoryImplTests, JSONOptLongTests, IncomingWhistleMessageHandlerTests, OpenWhistleUseCaseTests, WhistlePassThroughUseCaseTests, WhistlesViewModelTests, StartWhistleViewModelTests, OrgDirectoryViewModelTests, OrgDetailViewModelTests, OrgVerificationTests, WhistleScreenModelTests, WhistleComponentTests, OrgDetailHazeTests |
| F7 | Attachments | NyxBlobCrypto, NyxAttachments, NyxDomain, FeatureChat, FeatureCamera, FeatureAttachmentViewer, NyxAppCore | Done: the blob format, the media checks, the image re-encoder, the thumbnailer, the camera photo turn, and the voice, video and camera media; the blob control, the blob HTTP client, the whistle blob deletes, the attachment files and the picked-source inspector (see Attachments); the incoming handlers and the attachment use cases (see Domain); the outgoing, incoming and whistle attachment repositories (see Data); the transfers, the background tasks, the loader, the players and the exports built and registered by the composition root, which wires the chat's attachment seams, the camera and the viewer over them (see Composition root) | BlobCipherTest, BlobFixtureTest, BlobVerifierTest, HkdfTest, BlobBucketsTest, MediaSnifferTest, SniffFixtureTest, ContainerMetadataGuardTest, ContainerMetadataGuardMp4Test, Mp4MoovFirstTest, ImageReencoderTest, ImageReencoderDeviceTest, ThumbnailerTest, VoiceRecorderTest, VoiceWaveformTest, MediaCodecVoiceEncoderTest, AudioRecordVoiceSourceTest, VoiceDraftsTest, DraftPlaybackTest, VoiceRecordingRepositoryImplTest, TransformerVideoTranscoderTest, CameraVideosTest, CapturedFramesTest, BlobControlTest, BlobHttpClientTest, BlobUrlPolicyTest, WhistleBlobDeletesTest, AttachmentFileStoreTest, PickedSourceInspectorTest, OutgoingAttachmentRepositoryImplTest, IncomingAttachmentRepositoryImplTest, MessageRepositoryImplAttachmentTest, and the Attachments row of Domain | BlobCipherTests, BlobFixtureTests, BlobVerifierTests, HkdfTests, BlobBucketsTests, BlobIdTests, BlobByteStreamsTests, BlobSecrecyTests, MediaSnifferTests, SniffFixtureTests, GenericFilenamesTests, ContainerMetadataGuardTests, ContainerMetadataGuardMp4Tests, Mp4MoovFirstTests, Mp4TimeScrubberTests, ImageReencoderTests, ThumbnailerTests, CapturedPhotosTests, AnimatedImagesTests, EncoderMetadataDroppingSinkTests, ImageBuffersTests, VoiceRecorderTests, VoiceWaveformTests, AudioConverterVoiceEncoderTests, AudioEngineVoiceSourceTests, VoiceDraftsTests, DraftPlaybackTests, VoiceRecordingRepositoryImplTests, AVFoundationVideoTranscoderTests, SamplePumpsTests, CameraVideosTests, CapturedFramesTests, BlobControlTests, BlobHttpClientTests, BlobUrlPolicyTests, BlobTargetTests, WhistleBlobDeletesTests, AttachmentFileStoreTests, PickedSourceInspectorTests, OutgoingAttachmentRepositoryImplTests, IncomingAttachmentRepositoryImplTests, MessageRepositoryImplAttachmentTests, AppBundleTests, and the Attachments row of Domain |
| F8 | Push and background delivery | NyxPushCore, NyxPush, NotificationService | Done: the wake path of the notification service extension; the registrar, its APNs token and control channel, the switch, and the app's local notifications, their access and permission dialog (see Push); the app's wiring of them, the app delegate, the notification centre's delegate and the tap, in NyxAppCore (see Composition root) | WakePayloadTest, PushStateStoreTest, AndroidPushKeystoreTest, PushWakeHandlerTest, PushRegistrarTest, PushTokensTest, BackgroundDeliveryAvailabilityTest, BackgroundDeliverySettingRepositoryImplTest, NotificationAccessRepositoryImplTest, SystemIncomingNotifierTest, NotificationPermissionRequesterTest, NotificationIntentsTest (all but its token and `PendingIntent` cases), NotificationRouteHandlerTest (all but one), NotificationTapNavigationTest, NoFirebaseBeforePinTest (all but its Firebase cases), WakeNotifierCallersTest, IncomingNotifierCallersTest (see Push) | WakePayloadTests, PushStateStoreTests, PushKeyKeychainTests, DevicePushKeysTests, PushWakeHandlerTests, WakeTextsTests, WakeDeliveryTests, NSEKeyFreeTests, PushRegistrarTests, PushTokensTests, APNsTokenClientTests, MediatorPushControlTests, BackgroundDeliveryAvailabilityTests, BackgroundDeliverySettingRepositoryImplTests, BackgroundDeliverySwitchSignalTests, NotificationAccessRepositoryImplTests, SystemIncomingNotifierTests, SystemUserNotificationCenterTests, NotificationPermissionRequesterTests, ClearIncomingNotificationsUseCaseTests, NotificationIntentsTests, NotificationRouteHandlerTests, NotificationTapNavigationTests, NoFirebaseBeforePinTests, WakeNotifierCallersTests, IncomingNotifierCallersTests |
| F9 | Mediator transport | NyxProtocol, NyxNetwork, NyxNavia, NyxData, NyxDomain | Done: the frames (see Transport), and the pinned session, the WebSocket, the AUTH, the control plane, connectivity, the socket manager and its liveness monitor, the advertise writer (see Network), Navia (see Navia), the socket repository, the routing repository, the attribute reader and the inbound journal (see Data), the socket use cases, the re-advertise pass and `WebSocketInitializer` (see Domain); the composition root that wires them, in NyxAppCore (see Composition root) | MediatorEnvelopeTest, InboundMessageJsonTest, MediatorDirectFrameTest, WireLimitsTest, FrameTooLargeExceptionTest, ControlCorrelatorTest, MediatorControlClientTest, NetworkConnectivityRepositoryImplTest, WebSocketManagerConnectionTest, WebSocketManagerInboundPipelineTest, AckTrackerTest, UnpackAttemptsTest, WebSocketLivenessMonitorTest, MediatorAuthAdvertiserTest, MediatorAuthAdvertiserAttributesTest, ReadvertiseClosingAndWakeTest, WebSocketRepositoryImplTest, MediatorRoutingRepositoryImplTest, ReceiveDidAttributesReaderTest, ConnectWebSocketUseCaseTest, GetServerDidUseCaseTest, ReadvertiseReceiveDidsUseCaseTest, WebSocketInitializerSessionTest, WebSocketInitializerOutboxSweepTest, WebSocketInitializerReadvertiseTest, WebSocketInitializerPushRegistrationTest, FeaturesInboundPipelineTest, WhistleAcceptReceiptOrderingTest | MediatorEnvelopeTests, InboundMessageJsonTests, MediatorDirectFrameTests, WireLimitsTests, FrameTooLargeTests, MediatorPlaintextTests, TransportFixtureTests, OrgJSONFixtureTests, JSONCodeUnitTests, JSONNestingTests, ControlCorrelatorTests, MediatorControlClientTests, NetworkConnectivityRepositoryImplTests, CertificatePinningConfigTests, ATSPinParityTests, CertificatePinnerTests, SubjectPublicKeyInfoTests, ServerTrustPinningTests, NetworkLoggingTests, PinnedSessionTests, WebSocketTransportTests, MediatorEndpointTests, MediatorAuthenticatorTests, TransportSupportTests, WebSocketManagerConnectionTests, WebSocketManagerInboundPipelineTests, AckTrackerTests, UnpackAttemptsTests, WebSocketLivenessMonitorTests, DefaultNetworkTrackerTests, MediatorAuthAdvertiserTests, MediatorAuthAdvertiserAttributesTests, WhistleAdvertiseRegressionTests, ReadvertiseClosingAndWakeTests, WebSocketRepositoryImplTests, MediatorRoutingRepositoryImplTests, ReceiveDidAttributesReaderTests, InboxJournalRecorderTests, InboundJournalKillTests, ConnectWebSocketUseCaseTests, GetServerDidUseCaseTests, ObserveWebSocketConnectionUseCaseTests, ReadvertiseReceiveDidsUseCaseTests, WebSocketInitializerSessionTests, WebSocketInitializerOutboxSweepTests, WebSocketInitializerReadvertiseTests, WebSocketInitializerPushRegistrationTests, FeaturesInboundPipelineTests, WhistleAcceptReceiptOrderingTests |
| F9.1 | Offline (`44f4c670`) | NyxDomain, NyxData, NyxAppCore, NyxDesignSystem, NyxL10n | Done (see Platform differences, Offline). One calm connection strip, from the socket and the network together, shown after 3 s and gone at once; actions that need the network refuse with one message instead of a failed spinner; a message written offline stays sending and goes out by itself, in order, when a connection authenticates | ObserveConnectionIndicatorUseCaseTest, RequireConnectionUseCaseTest, NetworkOnlyGroupUseCasesTest, DownloadAttachmentUseCaseTest, GenerateInviteQrCodeWithRetryUseCaseTest, AcceptInvitationUseCaseTest, BuildLinkPreviewUseCaseTest, InviteRepositoryImplTest, GroupMembersViewModelTest, GlobalModalManagerTest, MessageRepositoryImplOutboxTest, MessageRepositoryImplSendOrderTest, MessageRepositoryImplGroupFanOutTest, RetryFailedMessagesUseCaseTest, ResendMessageUseCaseTest | ObserveConnectionIndicatorUseCaseTests, RequireConnectionUseCaseTests, NetworkOnlyGroupUseCasesTests, AttachmentUseCasesTests, GenerateInviteQrCodeWithRetryUseCaseTests, AcceptInvitationUseCaseTests, BuildLinkPreviewUseCaseTests, InviteRepositoryImplTests, GroupMembersViewModelTests, QrGenerateViewModelTests, GlobalModalManagerTests, BannerTests, MessageRepositoryImplOutboxTests, MessageRepositoryImplSendOrderTests, MessageRepositoryImplGroupFanOutTests, RetryFailedMessagesUseCaseTests, ResendMessageUseCaseTests |
| F9.2 | Landscape on iPhone (`727b78a5`) | NyxDesignSystem, FeatureOnboarding, FeatureLock, FeatureContacts, FeatureSettings, FeatureBackup, FeatureChat, NyxAppCore | Done (see Platform differences, Landscape) | LandscapeLayoutUiTest | LandscapeLayoutTests, ScrollingScreenColumnTests, BottomDialogLayoutTests, GroupMembersSheetLayoutTests, LoginLayoutTests, PinKeypadLayoutTests, TokenParityTests |
| F10 | Settings | FeatureSettings, NyxData, NyxDomain | Done: the display name, language, background delivery and notification access use cases (see Domain); the language and auto-download settings repositories (see Data); the Settings tab, its components and the terms view, in FeatureSettings, and the change-PIN screen, in FeatureOnboarding (see Screens); the tab's place in the tab bar and the navigation to the change-PIN, storage and terms screens, in NyxAppCore (see Composition root); Settings, Storage, its two screens, the daily auto-delete on `BGTaskScheduler` and the low-space banner, in FeatureSettings, FeatureChats, NyxData and NyxDomain, and the backup reminder with its row, its notification and its tap, in FeatureSettings, NyxPush, NyxData, NyxDomain and NyxAppCore (see Storage) | UpdateDisplayNameUseCaseTest, StorageRepositoryImplTest, AutoDeleteJobTest, LowSpaceTest, BackupReminderTest, GetAvailableLanguagesUseCaseTest, SetLanguageUseCaseTest, LanguageRepositoryImplTest, AutoDownloadSettingsRepositoryImplTest, ChangePinViewModelTest, SettingsViewModelTest, BackgroundDeliverySettingUseCasesTest (its four Settings cases) | UpdateDisplayNameUseCaseTests, LanguageUseCaseTests, LanguageRepositoryImplTests, LocaleManagerTests, AutoDownloadSettingsRepositoryImplTests, ChangePinViewModelTests, SettingsViewModelTests, SettingsScreenModelTests, SettingsComponentModelTests, SettingsResumeTrackerTests, SettingsPromptResultTests, SettingsEventRouterTests, BackgroundDeliverySettingUseCasesTests, MaterialSwitchTests, LanguageSelectionModalTests, SettingsModalHazeTests, StorageRepositoryImplTests, AutoDeleteJobTests, LowSpaceTests, StorageQueriesTests, StoragePreferencesTests, StorageWorkTests, StorageViewModelTests, StorageChatViewModelTests, StorageWorkViewModelTests, LowSpaceBannerViewModelTests, BackupReminderTests, PendingBackupRequestStoreTests, BackupReminderNotifierImplTests, BackupReminderViewModelTests, BackupReminderTapTests, BackupReminderWiringTests |
| L10n | Strings in 13 languages (ar and fa are right-to-left), in-app language | NyxL10n, `App/InfoPlist.xcstrings` | Done | NotificationStringsTest, WhistleAttachmentStringsTest | NotificationStringsTests, WhistleAttachmentStringsTests (all but `should give each warning its own text`, which is `WhistleAttachmentWarningTextTests` in NyxDesignSystemTests, beside `whistleAttachmentWarningText`), WhistleAttachmentWarningTextTests, CatalogCompletenessTests, TermsStringsTests, LanguageOverrideTests, InfoPlistLocalizationTests, PlatformWordingTests |

## Media in the chat

U14, U15 and U16 on iOS, as on Android:

- A single picture or video keeps its own shape in the bubble (`fitMediaSize`, from
  `NyxDimensions.attachmentMediaMaxHeight` and the bubble's width), drawn whole; an album's cells
  still fill their squares. A message of only pictures and videos runs edge to edge in the
  bubble's shape, and its time and failed mark sit over the corner on a scrim
  (`MediaTimeOverlay`). An outgoing item is sized from its source at once
  (`AttachmentSources.shownSize`), so the bubble does not jump when the preparation ends.
- A pill at the top of the list shows the date of the topmost message while the user scrolls
  (`FloatingDate`, `FloatingDatePill`) and fades 1.5 s after the list rests. The date separators
  are keyed by their day, and the year is in the label of another year.
- "Media, links and files" in the chat menu of every conversation, a whistle thread and a closed
  chat included, opens `ConversationMediaScreen` with Media (a grid), Links and Files tabs, each a
  window of the newest rows that grows by a page. The rows come from the `attachments` table by
  its own `conversation_id` and `message_timestamp` (database version 6), the mapping runs off the
  main actor, and a link is read out of the message's text and never fetched. A whistle thread's
  link is its domain alone.

Where iOS differs:

- iOS reads the user's scroll from a drag on the list and from its offset. iOS 17 has no scroll
  phase, so a list that has not moved for 120 ms is at rest; the pill hides 1.5 s after that.
- The three lists leave out a view-once message, one deleted for everyone and one past its time
  `expires_at`, and read again at the earliest time in the page, as Android's do. Not ported: the
  exclusion of a message that waits to be sent, which this schema has no status for, and the edited
  mark over a picture.
- The media screen is in FeatureChat, beside the link detector it reads links with, not a module
  of its own.

## Libraries

Libraries both apps take from the other Nyx repositories.

| Library | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Database: SQLite toolkit and encryption | Room 2.8.4 on `net.zetetic:sqlcipher-android` 4.21.0 (`SupportOpenHelperFactory`) | GRDB.swift 7.12.0, vendored in `Packages/Vendor/GRDB` with the GRDB+SQLCipher edits of its `Package.swift` (`NYX_VENDOR.md`), on SQLCipher 4.20.0, the binary XCFramework of SQLCipher.swift pinned exactly; licences in `THIRD_PARTY_NOTICES.md` and bundled in `NyxPersistence/Resources/Licenses` | Wired in (see Persistence) | | SchemaParityTests, CipherTests, DatabaseLicensesTests, SQLCipherLinkingTests |
| Navia (DIDComm v2 and its Askar store) | AAR `com.nyx:navia:6.1.0` and `com.nyx:navia-pt:6.1.0`, release assets of the navia repository: UniFFI Kotlin bindings over `libnavia_core.so`, loaded through JNA | `Packages/NaviaBindings`: the static `navia_coreFFI.xcframework` and its UniFFI Swift bindings, with navia-tor (the dynamic `navia_torFFI.xcframework` and its bindings, for the whistle transport) and go-pt (the static `NaviaPT.xcframework`), all from one navia build that `scripts/navia/fetch.sh` installs, at the navia commit in `Vendor/Navia/navia.lock` (release 6.1.0; the app links the core through NyxNavia, and navia-tor and go-pt through NyxTor, see Tor) | Wired in; NyxNavia over it (see Navia), NyxTor over navia-tor and go-pt (see Tor) | | `NaviaBindingsSmokeTests`, `NaviaTorPTSmokeTests` |

## Foundation

The base the other modules build on, in `NyxFoundation` (NyxCore). nyx-android paths are under
`app/src/main/java/com/nyx/nyxchat`.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Logging and its redaction | `utils/logging/Logger.kt` (`Logger`, `TaggedLogger`), `PerformanceTracker.measure` and `measureSuspend` | `NyxLog`, `LogSanitizer`, `LogSink` | Done | LoggerSanitizeTest, LoggerBlobRedactionTest | LoggerSanitizeTests, LoggerBlobRedactionTests (each case with the debug levels on and off), NyxLogTests |
| Constants | `constants/AppConstants.kt` | `AppConstants` | Done | StoreProbeConstantsTest | StoreProbeConstantsTests, AppConstantsTests |
| Base64url | `utils/Base64Url.kt` | `Base64Url` | Done | | Base64UrlTests |
| Blob ids | `data/attachments/BlobId.kt` | `BlobId` (shared by the descriptor codec and the blob layer) | Done | AttachmentDescriptorCodecTest (blob id cases) | BlobIdTests |
| Locks held across suspension points | coroutines `Mutex`; the per-conversation send queues of `MessageRepositoryImpl` and the per-DID locks of `MediatorAuthAdvertiser` | `AsyncLock`; `KeyedSerialExecutor` | Done | | AsyncLockTests, KeyedSerialExecutorTests |
| Clocks | `SystemClock.elapsedRealtime` and `System.currentTimeMillis`, injected as functions | `NyxClock`: `SystemClock`, and `ManualClock` for tests | Done | | ClockTests |
| Domain errors and results | `domain/model/AppError.kt`, `domain/model/Result.kt` | `AppError`, `AppResult` | Done | | AppErrorTests, AppResultTests |
| Key buffers | a `ByteArray` zeroed with `fill(0)` once used | `SecretBytes`: one allocation it owns, never copied, zeroed by `wipe()` and on release (see Keys) | Done | | SecretBytesTests |

Not ported: `constants/ErrorMessages.kt`, which maps errors to `R.string` ids, where an iOS screen names its `L10nKey` (and `AppError.validationError` carries
the resource name as `messageKey`).

## Attachments

The attachment layers ported so far. nyx-android paths are under
`app/src/main/java/com/nyx/nyxchat/data/attachments`.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Blob crypto: the `nyx-blob-1` format (nyx-android's attachments protocol) | `crypto/BlobCipher.kt` (`BlobCipher`, `EncryptedBlob`, `BlobChunkReader`, `BlobRandomAccess`, `BlobKeys`), `crypto/BlobVerifier.kt`, `crypto/NyxBlob.kt`, `crypto/Hkdf.kt`, `crypto/BlobBuckets.kt`, `crypto/BlobFormatException.kt`, `BlobId.kt`; the shared vectors `app/src/test/resources/blob_fixture.json` | `NyxBlobCrypto/Cipher`: the same types, `BlobFormatError` for `BlobFormatException`, and `BlobByteSource`, `BlobByteSink` and `BlobRandomAccess` with their `Data` and file conformers (`BlobByteStreams.swift`); `Tests/Fixtures/blob_fixture.json`, byte for byte | Done | BlobCipherTest, BlobFixtureTest, BlobVerifierTest, HkdfTest, BlobBucketsTest; `AttachmentDescriptorCodecTest` for the blob id | BlobCipherTests, BlobFixtureTests, BlobVerifierTests, HkdfTests, BlobBucketsTests (navia-wasm's `padded_size` table, a sweep of the whole range against `NyxBlobReference.bucketClasses()`, the plain second implementation, ported as test code, and the mediator's 44 grantable classes), BlobByteStreamsTests, BlobSecrecyTests |
| Content sniffing (nyx-android's attachments protocol) | `crypto/MediaSniffer.kt` (`MediaSniffer`, `SniffedType`); the shared ZIP container vectors `app/src/test/resources/sniff_fixture.json` | `NyxBlobCrypto/Media`: `MediaSniffer`, `SniffedType`, with `MediaSniffer.jpegFrame` calling NyxProtocol's `JpegFrame.read`; `Tests/Fixtures/sniff_fixture.json`, byte for byte | Done | MediaSnifferTest (all but its three JPEG frame cases, which JpegFrameTests ports), SniffFixtureTest | MediaSnifferTests, SniffFixtureTests (with `SniffFixtureGenerator` and `TestZip`, ported as test code, writing the fixture's text byte for byte) |
| Generic names of whistle files | `GenericFilenames.kt` | `GenericFilenames` | Done | `MessageRepositoryImplAttachmentTest` (its whistle file names) | GenericFilenamesTests, `MessageRepositoryImplAttachmentTests` (its whistle file names) |
| Guard before encryption | `media/ContainerMetadataGuard.kt` (`ContainerMetadataGuard`, `GuardResult`, `Mp4Check`, `Mp4Refusal`) | `ContainerMetadataGuard`, `GuardResult`, `Mp4Check`, `Mp4Refusal`, with `MediaFile` for the file reads | Done | ContainerMetadataGuardTest, ContainerMetadataGuardMp4Test | ContainerMetadataGuardTests, ContainerMetadataGuardMp4Tests (each case for case, with `TestJpeg`, `TestPng`, `TestImages` and `TestMp4` ported as test code) |
| Moov ahead of the samples | `media/Mp4MoovFirst.kt` | `Mp4MoovFirst` | Done | Mp4MoovFirstTest | Mp4MoovFirstTests (on `TestRecordings`, see Platform differences) |
| Image media: re-encoding a picked photo | `media/ImageReencoder.kt` (`ImageReencoder`, `ImageGeometry`, `ReencodeRefusal`, `ReencodeOutcome`, `OutputBox`, `BitmapEncoder`), `media/AnimatedImages.kt`, and the image half of `media/EncoderStreams.kt` (`EncodedImage`, `CappedBuffer`, `IccProfileDroppingStream`) | `NyxAttachments/Media/Image`: `ImageReencoder`, `ImageGeometry`, `ReencodeRefusal`, `ReencodeOutcome` (its `Reencoded` owns a `SecretBytes`, for `EncodedImage`), `OutputBox`, `BitmapEncoder`, `AnimatedImages`; `CappedImageOutput` for `CappedBuffer`, `EncoderMetadataDroppingSink` for `IccProfileDroppingStream`, and `ZeroingBuffer`, the source's memory | Done; output bytes differ (see Platform differences, Image encoder) | ImageReencoderTest, ImageReencoderDeviceTest | ImageReencoderTests (each case once, on ImageIO, with `TestImages`, `TestBitmap`, `TestWebp`, `TestJpeg`, `TestPng` and `TestDeflate` ported as test code in NyxTestSupport; the device test's two cases on the simulator's ImageIO, its HEIC written in the test and its gain map Apple's, see Platform differences, Image decoder; and iOS's own cases), AnimatedImagesTests, EncoderMetadataDroppingSinkTests, ImageBuffersTests |
| Image media: thumbnails | `media/Thumbnailer.kt` (`Thumbnailer`, `ThumbnailOutcome`) | `Thumbnailer`, `ThumbnailOutcome` | Done; thumbnails are larger at each quality step (see Platform differences, Image encoder) | ThumbnailerTest | ThumbnailerTests (its guard case with an XMP APP1, see Platform differences, Encoder metadata; and iOS's own cases) |
| Image media: camera photos turned upright | `media/CapturedPhotos.kt` | `CapturedPhotos`, taking and returning `SecretBytes` | Done | CapturedFramesTest (its four cases that turn a frame upright) | CapturedPhotosTests (and iOS's own cases) |
| Blob control: the `blob-*` requests | `control/BlobControl.kt`, `control/BlobControlResult.kt` (`BlobControlResult`, `BlobControlFailure`, `BlobRetry`, `BlobUploadGrant`, `BlobDownloadGrant`), `control/BlobGrants.kt` | `NyxAttachments/Control`: `BlobControl`, over NyxNetwork's `MediatorControlClient` and `ControlCorrelator`, the same results and grants, and `BlobGrants` | Done | BlobControlTest | BlobControlTests (on the real control client, with the pack and write fakes of `MediatorControlClientTests` and a `TestClock`) |
| Blob HTTP: the PUT, the status query and the GET | `transfer/BlobHttpClient.kt` (with its results), `transfer/BlobHttpClientFactory.kt`, `transfer/BlobUrlPolicy.kt`, `transfer/UploadSession.kt`, `transfer/BlobTarget.kt`, `transfer/BlobUploads.kt`, `transfer/BlobDownloads.kt` | `NyxAttachments/HTTP`: `BlobHttpClient` (`BlobPutResult`, `BlobGetResult`, `BlobHttpFailure`), `BlobHttpClientFactory` (`BlobSession`, `BlobHostGuard`, `BlobServerTrust`), `BlobUrlPolicy`, `UploadSession`, `BlobTarget`, `BlobTransport`, `BlobUploads`, `BlobDownloads`; the pins are NyxNetwork's `CertificatePins.blobHostConfigs`, checked with `ServerTrustPinning`, and the URLs are read with NyxProtocol's `JavaURI` | Done; on `URLSession` (see Platform differences, Blob HTTP) | BlobHttpClientTest, BlobUrlPolicyTest | BlobHttpClientTests (against `LoopbackHTTPServer`, a local HTTPS server on a certificate made for the run, `TestTls`; and iOS's own cases), BlobUrlPolicyTests (and iOS's own cases), BlobTargetTests, JavaURITests (the raw components) |
| Blob deletes after a whistle fetch | `transfer/WhistleBlobDeletes.kt` | `WhistleBlobDeletes`, `PeerDeleteState`, and `BlobDeleteQueue`, the delete-state queries of `AttachmentStore` | Done | WhistleBlobDeletesTest | WhistleBlobDeletesTests (on a real `AttachmentStore` over SQLCipher in a folder of the test's own, where Android runs Room in memory; and iOS's own cases) |
| Attachment files and the orphan sweep | `AttachmentFileStore.kt` | `NyxAttachments/Store`: `AttachmentFileStore`, `LocalFileNameError` | Done; under Application Support (see Platform differences, Attachment files) | AttachmentFileStoreTest | AttachmentFileStoreTests (and iOS's own cases: the protection and backup exclusion of both directories, and the deletes' names) |
| Picked sources and their inspection | `AttachmentSources.kt` (`SourceDescription`, `SourceGoneException`), `PickedSourceInspector.kt` | `AttachmentSources`, `SourceDescription`, `SourceGoneError`; `PickedSourceInspector`, over them and `VideoLengthProbe` | Done but the sources' implementation (see below) | PickedSourceInspectorTest | PickedSourceInspectorTests (with `FakeAttachmentSources` and `FakeVideoLengthProbe`) |
| Container times and metadata boxes of an export | Media3's metadata provider in `media/TransformerVideoTranscoder.kt` (`Mp4TimestampData(0, 0)` as the muxer's only entry) | `Mp4TimeScrubber` (NyxBlobCrypto), which `AVFoundationVideoTranscoder` runs on every export | Done | the metadata provider cases of TransformerVideoTranscoderTest (Android's only, see Platform differences) | Mp4TimeScrubberTests |
| Voice notes: recorder, waveform, encoder, microphone | `media/VoiceRecorder.kt` (`VoiceRecorder`, `VoiceRecording`, `RecordingStart`, `VoiceRecorderState`, `VoiceMp4Writer`), `media/VoiceWaveform.kt`, `media/VoiceEncoder.kt` (`VoiceEncoder`, `EncodedAudioSink`, `MediaCodecVoiceEncoder`), `media/VoiceAudioSource.kt` (`VoiceAudioSource`, `AudioRecordVoiceSource`) | `NyxAttachments/Media/Voice`: `VoiceRecorder`, `VoiceRecording`, `RecordingStart`, `VoiceRecorderState`, `VoiceMp4Writer`, `VoiceWaveform`, `VoiceEncoder`, `EncodedAudioSink`, `AudioConverterVoiceEncoder`, `VoiceAudioSource`, `AudioEngineVoiceSource`, with `MicrophoneAccess` and `SystemMicrophoneAccess` for the grant | Done | VoiceRecorderTest, VoiceWaveformTest, MediaCodecVoiceEncoderTest, AudioRecordVoiceSourceTest | VoiceRecorderTests, VoiceWaveformTests, AudioConverterVoiceEncoderTests, AudioEngineVoiceSourceTests (each case for case; see Platform differences) |
| Voice drafts and the recording port | `media/VoiceDraft.kt` (`VoiceDrafts`, `VoiceDraft`, `VoiceDraftResult`, `VoiceDraftFailure`), `media/VoiceRecordingRepositoryImpl.kt` | `VoiceDrafts`, `VoiceDraft`, `VoiceDraftResult`, `VoiceDraftFailure`, `VoiceRecordingRepositoryImpl` (NyxDomain's `VoiceRecordingRepository`) | Done | VoiceDraftsTest, VoiceRecordingRepositoryImplTest | VoiceDraftsTests (on `TestMediaFiles`), VoiceRecordingRepositoryImplTests |
| Video transcode | `media/VideoTranscoder.kt` (`VideoTranscoder`, `VideoProbe`, `VideoRefusal`, `VideoProbeOutcome`, `TranscodeOutcome`), `media/TransformerVideoTranscoder.kt` | `NyxAttachments/Media/Video`: the same types, `VideoTranscoderLimits`, `AVFoundationVideoTranscoder` | Done | TransformerVideoTranscoderTest (all but its metadata provider cases), Media3LogsTest (Android's only) | AVFoundationVideoTranscoderTests (real transcodes on `TestMedia`), SamplePumpsTests (iOS's only), with `FakeVideoTranscoder` ported as test code |
| Camera videos and frames, and the sources they are read through | `CameraVideos.kt`, `CapturedFrames.kt`, `CapturedFrameSources.kt` | `CameraVideos` (NyxDomain's `CameraVideoRepository`), `CapturedFrames` (`CapturedPhotoRepository`), `CapturedFrameSources`, over `AttachmentSources` (`SourceDescription`, `SourceGoneError`) and `MediaFileStore` | Done; `CapturedFrames` keeps each frame through `CapturedPhotos.upright`, as Android's does | CameraVideosTest, CapturedFramesTest (its `AttachmentFileStore.isLocalFileName` case goes with the file store) | CameraVideosTests, CapturedFramesTests (on `TestMediaFiles`) |
| Transfer store and outcomes | `transfer/TransferStore.kt` (`UnfinishedWork`, `Replacement`), `transfer/TransferOutcomes.kt` (`TransferPhase`, `SendFailure`, `PrepareOutcome`, `UploadOutcome`, `DownloadOutcome`, `TappedDownloads`, `TransferPassResult`, `TransferFailure`, `TransferFailures`) | `NyxAttachments/Transfer`: `TransferStore` (also the `BlobDeleteQueue` of the whistle deletes; `UnfinishedWork`, `Replacement`), the same outcomes, `TransferFailures` observable as `observeRecorded()` | Done; `update` keeps the compare-and-set columns as its transaction reads them (see Platform differences, Transfer store) | TransferStoreTest | TransferStoreTests (on a real store over SQLCipher in a folder of the test's own, where Android runs Room in memory) |
| Download store | `transfer/DownloadStore.kt` (`Origin`) | `DownloadStore` (`Origin`) | Done | through ItemDownloaderTest and AutoDownloadsTest | through ItemDownloaderTests and AutoDownloadsTests |
| Preparing an item: step 2 of the send pipeline | `transfer/ItemPreparer.kt` | `ItemPreparer`, over `AttachmentSources`, `AttachmentFileStore`, `BlobCipher`, `ImageReencoder`, `Thumbnailer`, `VideoTranscoder` and NyxDomain's `SessionUsableCheck`; `AttachmentFileStore` is also the `MediaFileStore` of the camera's captures | Done; a retried read error is a POSIX, Cocoa or URL error (see Platform differences, Item preparer) | ItemPreparerTest, ItemPreparerImageTest, ItemPreparerVideoTest, ItemPreparerCameraVideoTest, ItemPreparerCapturedFrameTest | ItemPreparerTests, ItemPreparerImageTests (all but the API 26 decoder seam, see below), ItemPreparerVideoTests, ItemPreparerCameraVideoTests, ItemPreparerCapturedFrameTests |
| Uploading an item: step 3 of the send pipeline | `transfer/ItemUploader.kt` | `ItemUploader`, over `BlobGrants` and `BlobUploads` | Done | ItemUploaderTest | ItemUploaderTests |
| Downloading an item | `transfer/ItemDownloader.kt` | `ItemDownloader`, over `BlobGrants`, `BlobDownloads`, `BlobVerifier`, `MediaSniffer` and `DownloadStore`; the `.part` is written through `PartFileOutput`, which tests replace | Done | ItemDownloaderTest | ItemDownloaderTests |
| Automatic downloads | `transfer/AutoDownloadPolicy.kt` (`DownloadNetwork`, `AutoDownloadDecision`), `transfer/AutoDownloadCounts.kt`, `transfer/AutoDownloads.kt` (`DownloadConditions`) | `AutoDownloadPolicy`, `DownloadNetwork`, `AutoDownloadDecision`, `AutoDownloadCounts`, `AutoDownloads`, `DownloadConditions`; the `AutoDownloadPreferences` port is now NyxDomain's, which NyxData's `UserAutoDownloadPreferences` answers | Done | AutoDownloadPolicyTest, AutoDownloadCountsTest, AutoDownloadsTest | AutoDownloadPolicyTests, AutoDownloadCountsTests, AutoDownloadsTests (on a real store over SQLCipher) |
| Download conditions and foreground starts | `transfer/PlatformDownloadConditions.kt`, `transfer/AppForegroundStarts.kt` | `PlatformDownloadConditions`, over NyxNetwork's `ApplicationProcessLifecycle` and `NWPathMonitorSource`, now public; `AppForegroundStarts` (NyxDomain's `AppVisibility`) | Done; the network's kind is read from the path (see Platform differences, Download conditions) | (none) | PlatformDownloadConditionsTests (iOS's own) |
| Transfer passes and the job body | `transfer/TransferRunner.kt`, `transfer/TransferJob.kt` (`TransferJobOutcome`) | `TransferRunner`, `TransferJob`, `TransferJobOutcome`, and `TransferForegroundRefused`, what the background time's seam throws when the system gives none | Done | TransferRunnerTest, TransferJobTest | TransferRunnerTests (on a real store over SQLCipher; the back-off sleeps recorded and the preparation wait on a `TestClock`), TransferJobTests |
| Transfer manager | `transfer/TransferManager.kt` | `TransferManager` (NyxDomain's `AttachmentTransferRepository`), following the session and its triggers, the authenticated connections and the foreground starts, in a task of its own | Done; the lock's part is split in two (see Platform differences, App lock cleanups) | TransferManagerTest | TransferManagerTests (on a real store over SQLCipher; see below) |
| Transfer scheduling and jobs | `transfer/TransferScheduler.kt` (`ScheduleResult`, `PlatformTransferScheduler`), `transfer/TransferWorker.kt`, `transfer/PrepareService.kt`, `transfer/UserTransferJobService.kt` (`JobRuns`), `transfer/TransferNotifications.kt` | `TransferScheduler`, `ScheduleResult`, `PlatformTransferScheduler`, `TransferWorker`, `PrepareService`, `UserTransferJobService` (`JobRuns`), `TransferNotifications`, over the seams of `Transfer/TransferPlatform.swift` (`BGTaskScheduler`, `BGProcessingTask`, `BGContinuedProcessingTask`, `UIApplication.beginBackgroundTask`) | Done; the task identifiers are registered by the composition root (see below, and Composition root); on the BackgroundTasks framework (see Platform differences, Transfer jobs) | PlatformTransferSchedulerTest, PrepareServiceTest, UserTransferJobServiceTest | PlatformTransferSchedulerTests, UserTransferJobServiceTests (each case for case, and iOS's own cases), PrepareServiceTests, TransferWorkerTests, TransferNotificationsTests (iOS's own) |
| Attachments' part of the app lock | `transfer/TransferLockCleanup.kt` | `TransferLockCleanup` (FeatureLock's `AppLockCleanup`), over the ports `ExportDirectoryCleanup`, `AttachmentPlayersCleanup` and `AttachmentImageCacheCleanup`, which S10.5's `ExportDirectory`, `AttachmentPlayers` and `AttachmentMemoryCache` conform to | Done | through TransferManagerTest | through TransferManagerTests |
| The send path's attachments | `transfer/RoomOutgoingAttachments.kt` | `RoomOutgoingAttachments` (NyxDomain's `OutgoingAttachments`), over `AttachmentStore`, `AttachmentSources` and `AttachmentFileStore`, the fallback lines from NyxL10n | Done | through MessageRepositoryImplAttachmentTest | RoomOutgoingAttachmentsTests (iOS's own: the expectations of MessageRepositoryImplAttachmentTest that `RoomOutgoingAttachments` answers), MessageRepositoryImplAttachmentTests (in NyxDataTests, over the real `RoomOutgoingAttachments`; see Data, Message repository) |
| Image decode: a peer's image or thumbnail | `decode/IsolatedImageDecoder.kt` (`IsolatedImageDecoder`, `ImageSource`, `DecodeResult`, `DecodeFailure`), `decode/ImageDecodeEngine.kt` (`ImageDecodeEngine`, `DecodeOutcome`), `decode/DecoderProtocol.kt` (`DecodeLimits`, `DecodeKind`, `ImageFormat`, `PixelSize`, `DecodeRequest`; the reply's `DecoderProtocol`, `DecodeStatus` and `ReplyHeader`), `decode/DecoderConnection.kt`, `decode/IsolatedImageDecoderService.kt`, `decode/IsolatedProcess.kt` | `NyxAttachments/Decode`: `HardenedImageDecoder` (`ImageSource`) for `IsolatedImageDecoder`, running `ImageDecodeEngine` in the app's process; `DecodeResult`, which is also Android's `DecodeOutcome`; `DecodeLimits`, `DecodeKind`, `ImageFormat`, `PixelSize`, `DecodeRequest`; `DecodeFailure` in NyxDomain, which `AttachmentViewError.decodeFailure` carries, without `BAD_REPLY`, `SERVICE_DIED` and `UNAVAILABLE`. The reply, the connection, the service and `IsolatedProcess` have no counterpart | Done; in the app's process (see Platform differences, Image decoder isolation) | IsolatedImageDecoderTest, IsolatedImageDecoderServiceTest, DecoderProtocolTest, IsolatedProcessTest, IsolatedImageDecoderDeviceTest (instrumented) | HardenedImageDecoderTests, ImageDecodeEngineTests, DecodeRequestTests (see below) |
| Link preview picture | `decode/DecoderProtocol.kt` (`DecodeKind.LINK_PREVIEW`, `DecodeLimits`), `view/LinkPreviewThumbFetcher.kt`, `Thumbnailer.forLinkPreview()`, `LinkPreviewFetcher.thumbnailOf` | `DecodeKind.linkPreview` (JPEG only, 32 768 bytes and 256 px; `DecodeRequest.problem()` refuses every other format for every kind but an image), `AttachmentImageRef.linkPreview(messageId:)` (the message id as the reference, so the thumbnail comes through the same loader, memory cache and hardened decoder as an attachment image), `NyxAttachmentFetcher`'s `.linkPreview` part (missing, a type that is not JPEG, a closed session), `AttachmentViewStore.linkPreviewThumb`, `Thumbnailer.forLinkPreview()` and `LinkPreviewThumbnailer` (a picture that sniffs as JPEG or PNG, decoded by `HardenedImageDecoder`, written again as a baseline JPEG of at most 256 px and 32 768 bytes) | Done | DecoderProtocolTest, AttachmentImageLoaderTest, ThumbnailerTest | DecodeRequestTests, AttachmentImageDecoderTests, NyxAttachmentFetcherTests, AttachmentImageLoaderTests, ThumbnailerTests, LinkPreviewThumbnailerTests |
| Viewing images: the view store, the fetcher, the decoder step, the memory cache and the loader | `view/AttachmentViewStore.kt` (`Readability`), `view/BlobPlaintextSource.kt`, `view/NyxAttachmentFetcher.kt` (`AttachmentImageMetadata`), `view/IsolatedImageDecoderDecoder.kt`, `view/AttachmentMemoryCache.kt`, `view/AttachmentImageComponents.kt` (`AttachmentRequestInterceptor`, `AttachmentImageKeyer`), `view/AttachmentViewException.kt` | `NyxAttachments/View`: `AttachmentViewStore` (`Readability`), `BlobPlaintextSource`, `NyxAttachmentFetcher` (`FetchedImage`, the source result with its metadata), `AttachmentImageDecoder` (`DecodedAttachmentImage`), `AttachmentMemoryCache` over `NSCache`, and `AttachmentImageLoader` (NyxDomain's `AttachmentImageLoading`) for Coil's loader with the components, keyed `nyx-attachment:<PART>:<id>` as the keyer keys; the exception is NyxDomain's `AttachmentViewError` | Done; no image library and no disk cache (see Platform differences, Attachment image loader) | NyxAttachmentFetcherTest, IsolatedImageDecoderDecoderTest, AttachmentImageLoaderTest | NyxAttachmentFetcherTests, AttachmentImageDecoderTests, AttachmentImageLoaderTests (one case on the real SQLCipher database and the real decoder; see below) |
| Playback: the data source, the players and the playback port | `view/BlobDataSource.kt`, `view/AttachmentPlayerFactory.kt` (`AudioVideoRenderersFactory`), `view/AttachmentPlayers.kt`, `view/AttachmentPlaybackRepositoryImpl.kt` | `BlobDataSource` (`BlobDataSpec` and `BlobDataSourceError` for Media3's `DataSpec` and `DataSourceException`), which `BlobResourceLoader`, the asset's resource loader, serves to `AVPlayer`; `AttachmentPlayerFactory` (`UnplayableKindError`), `AttachmentPlayers`, `AttachmentPlaybackRepositoryImpl` (NyxDomain's `AttachmentPlaybackRepository`) | Done; on AVFoundation (see Platform differences, Attachment players) | BlobDataSourceTest, AttachmentPlayerFactoryTest | BlobDataSourceTests, BlobResourceLoaderTests (iOS's own), AttachmentPlayerFactoryTests (see below) |
| Export: the policy, the saved names, the export directory and the exporter | `export/ExportPolicy.kt`, `export/SavedDocuments.kt`, `export/ExportDirectory.kt`, `export/ExportedFile.kt`, `export/AttachmentExporter.kt`, `export/AttachmentExportRepositoryImpl.kt` | `NyxAttachments/Export`: `ExportPolicy`, `SavedDocuments`, `ExportDirectory` in `Application Support/tmp/exports/`, `ExportedFile`, `AttachmentExporter`, `AttachmentExportRepositoryImpl` (NyxDomain's `AttachmentExportRepository`) | Done (see Platform differences, Export directory) | ExportPolicyTest, SavedDocumentsTest, ExportDirectoryTest, AttachmentExporterTest, AttachmentExportRepositoryImplTest | ExportPolicyTests, SavedDocumentsTests, ExportDirectoryTests, AttachmentExporterTests (on `blob_fixture.json`'s `size_1000` for the fixture case), AttachmentExportRepositoryImplTests (see below) |
| Handing a copy to another app, and saving on the device | `export/ExportFileProvider.kt` (`ExportDirectoryProvider`), `export/ExportIntents.kt` (`ExportHandoffContract`), and the screens' SAF `CreateDocument` | `ExportItemSource`, the share sheet's item, for the provider; `ExportShareSheet` (`ShareSheetRequest`), `ShareSheetExport` and `ActivityShareSheetPresenter` behind `ShareSheetPresenting` for the intents and the contract; `DocumentPickerExport` and `DocumentPickerPresenter` behind `DocumentExportPresenting` for "Save to device" | Done; through the share sheet and the document picker, and a video's "Open with" through the system player (see Platform differences, Sharing an export, A video's Open with and Saving on the device) | ExportFileProviderTest, ExportIntentsTest | ExportItemSourceTests, ExportShareSheetTests, ExportVideoPlayerTests (iOS's own), DocumentPickerExportTests (iOS's own; see below) |

`FilenameSanitizer` is in NyxProtocol, with the descriptor it cleans (see Protocol). Android's
`TransferWorkerFactory` has no counterpart: iOS has no WorkManager to build the worker, which the
composition root builds itself. Of `ImageReencoder.kt`, the `BitmapFactory` and `ExifInterface` decode path of API 26 and
27 and its `sdkInt` seam are not ported: iOS has one decoder, ImageIO, so `ImageReencoderTest`'s
`eachPath` runs each case once (see Platform differences, Image decoder).

Of the picked sources, `AttachmentSources` is a port here: its implementation, over the photo and
document pickers where Android's reads a `content://` URI through `ContentResolver`, goes with
the attach sheet, and the video transcoder answers `VideoLengthProbe`, which Android's inspector
reads as `VideoTranscoder.probe` (see Platform differences, Picked sources).

Cases of the blob layers ported another way:

- `BlobControlTest`: where Android runs the background follower with `runCurrent()`, a case waits
  until the connection is judged (`BlobControl.judgedConnectionID`), and the 10 s wait runs on a
  `TestClock`.
- `BlobHttpClientTest`: the cases that read an `OkHttpClient`'s interceptors, cookie jar, cache
  and timeouts read the session's `URLSessionConfiguration`, and the interceptor on the builder
  it is given is a `URLProtocol` class on the configuration it is given. The two debug-build pin
  cases check that the app's client enforces its pins in every build, as the app's session does,
  and that the debug reading (`BlobHttpClientFactory.pins(debug: true)`) keeps only the hosts
  that ask for it. The timeout cases wait 0.3 s of real time, as `URLSession` reads no test
  clock. iOS adds the header digits, a `Retry-After` of more than nine digits and the mapping of
  session errors.
- `BlobUrlPolicyTest`: ported as it stands after nyx-android 81e0209: the relay is the one
  transport, so there is no `gcs` URL to keep as written; iOS adds the policy built from the
  mediator config.
- `WhistleBlobDeletesTest`: where Android runs the passes with `runCurrent()`, a case waits until
  `WhistleBlobDeletes.passCount` shows them ended. iOS adds an item with no blob and a storage
  failure.
- `PickedSourceInspectorTest`: the WebPs are lossless (`TestWebp`), and the MP4 and QuickTime
  files are their `ftyp` and an `mdat`, all the sniffer reads, where Android's MP4 is
  `TestMp4.file()`. iOS adds the description of a source and a cancelled probe.

Cases of the transfer items ported another way. Their fakes are nyx-android's: `FakeBlobGrants`
and `FakeAttachmentSources` answer as Android's do, and the GETs and PUTs of `FakeBlobDownloads`
and `FakeBlobUploads` are closures the case writes.

- `AutoDownloadsTest`: where Android runs the downloads in the test's background scope with
  `runCurrent()`, a step that leaves nothing to happen waits until `AutoDownloads.isIdle`, and a
  step that ends a download waits for the state the item ends in. A GET held open waits for its
  cancel, and the retry waits and the connections are closures of the internal initializer, so
  no case waits on a timer. Waiting for a state is a bounded poll that yields for 1 ms between
  reads and gives up after 20 s; it never decides an outcome by elapsed time.
- `ItemDownloaderTest`: a full device is a `PartFileOutput` that throws `POSIXError(.ENOSPC)`,
  where Android's stream throws an `IOException`. Kotlin's `Random(seed).nextBytes` is
  `seededBytes`, a generator of the tests' own, so the objects have Android's sizes and other
  bytes. The clock is a closure.
- `ItemPreparerImageTest`: the case of a re-encoded photo that carries metadata writes an XMP
  APP1, where Android's writes an Exif APP1, which `EncoderMetadataDroppingSink` drops on iOS
  before the guard sees it (see Platform differences, Encoder metadata).
- `ItemPreparerVideoTest`: the case that transcodes a picked video does not check that the frame
  handed to the thumbnailer is recycled: a `CGImage` has nothing to recycle and is released with
  its last reference. iOS adds a pass cancelled during a probe that then answers refused (see
  Platform differences, Item preparer).
- `ItemPreparerCameraVideoTest`, `ItemPreparerCapturedFrameTest`: the picker's sources behind
  `CapturedFrameSources` are an empty `FakeAttachmentSources`, where Android's are its
  `ContentResolverAttachmentSources`, and the lock's cleanup runs on the main actor.
- `TransferStoreTest`, `ItemPreparerTest`, `ItemUploaderTest`, `AutoDownloadPolicyTest` and
  `AutoDownloadCountsTest` are ported as they are.

Not portable: `ItemPreparerImageTest`'s `should prepare a photo the same way on API 26 through the
decoder seam`. iOS has one decoder, ImageIO, and no `sdkInt` seam (see Platform differences, Image
decoder). nyx-android has no test of `PlatformDownloadConditions` or `AppForegroundStarts`; iOS
adds `PlatformDownloadConditionsTests`, for the path's kinds, the first reading, the monitor's
stop and the foreground starts. iOS also adds `StateCellTests` in NyxDomainTests, for the
deadlock below (Platform differences, Observed values), and `AndroidTextNumberTests` in
NyxProtocolTests, for the number reads the counts use.

The transfer jobs' task identifiers, which the composition root registers and wires into the
app (`NyxAppDelegate`, see Composition root; `AppBundleTests` holds `Info.plist` to them):

- `BGTaskSchedulerPermittedIdentifiers` in `App/Info.plist`: the queued work,
  `com.nyx.nyxchat.transfer.queued` (`PlatformTransferScheduler.queuedTaskIdentifier`), the
  retries of the continued tasks, `com.nyx.nyxchat.transfer.retry.upload` and
  `com.nyx.nyxchat.transfer.retry.download` (`uploadRetryTaskIdentifier`,
  `downloadRetryTaskIdentifier`), and the continued tasks' two wildcards,
  `com.nyx.nyxchat.transfer.upload.*` and `com.nyx.nyxchat.transfer.download.*`
  (`uploadTaskPattern`, `downloadTaskPattern`), under which the upload and the download are
  submitted as `com.nyx.nyxchat.transfer.upload.job` and
  `com.nyx.nyxchat.transfer.download.job`. `UIBackgroundModes` lists `processing`, which a
  `BGProcessingTask` needs.
- Before the app finishes launching, `BGTaskScheduler.shared.register` for the queued identifier
  and for each retry identifier hands its `BGProcessingTask` to `TransferWorker.handle(_:)`, and
  on iOS 26 and later each wildcard hands its `BGContinuedProcessingTask` to
  `UserTransferJobService.handle(_:)`.
- `TransferLockCleanup` is among the app lock's cleanups, built over the one
  `AttachmentPlayers`, `AttachmentMemoryCache` and `ExportDirectory` of the app, the ones
  `AttachmentPlayerFactory`, `AttachmentImageLoader` and `AttachmentExporter` take, and
  `TransferManager` over that `ExportDirectory` too. `TransferManager` takes the socket
  repository and `AppForegroundStarts`, and follows their connections and foreground starts
  itself.

Cases of the transfer jobs ported another way:

- `TransferManagerTest`: Android's lock is one suspending `onLocked()`; a case runs
  `TransferLockCleanup.onLocked()` on the main actor and then `finishAfterLock()` (see Platform
  differences, App lock cleanups), so "before its first suspension" is `onLocked()`'s return. The
  export directory, the players and the image cache are fakes of S10.5's ports
  (`FakeExportDirectory`, `FakeAttachmentPlayers`, `FakeAttachmentImageCache`), where Android's
  cases run its `ExportDirectory`, `AttachmentPlayers` and `AttachmentMemoryCache`; a copy handed
  to another app is a file the fake puts in the directory. iOS adds a case for each of the real
  types through the lock (`should pause and release the real players at the lock`, `should empty
  the real image memory cache at the lock`, `should empty the real export directory at the lock
  and stop its timers`). The triggers are a stream per manager
  that every emit reaches, as Android's `MutableSharedFlow` reaches every collector, and the
  upload pass's wait for a preparation runs on a `TestClock`. A voice note recorded at the lock
  is a microphone that reads until it is released and an encoder that writes nothing. iOS adds
  the lock's steps each running past a part that cannot be built (`tmp/` still emptied, the jobs
  still cancelled, at the lock and at a logout), and the preparation's background time running
  out beside an upload pass, over the real runner: the transcode stops, the upload goes on, and
  the next foregrounding asks for the preparation again.
- `PlatformTransferSchedulerTest`: API 34 and later is iOS 26 and later, and below API 34 is iOS
  17 to 25, through the scheduler's `continuedProcessing` seam. A continued task takes no
  estimate of its bytes and always has a network, so the checks of a user-initiated job's
  estimate and required network have nothing to read; a case checks the request is its fixed
  identifier and title and nothing else. WorkManager's job ids are the task identifiers: the
  case keeps the three apart, each continued task under its own wildcard and every one under the
  app's bundle identifier. iOS adds a continued task the system refuses outside the foreground,
  and the titles.
- `UserTransferJobServiceTest`: the platform's stop of a job is the continued task's expiration,
  and `JobRuns.start` returns its task, so a case waits for a run's end rather than running the
  scheduler. iOS adds the title, the progress and the completion of each task, the back-off of
  its direction and the reschedule at the next connection or foregrounding that a task the system
  ends, or a run that asks for a retry, arms, and the back-off started again by a task that ends
  otherwise.
- `TransferRunnerTest`, `TransferJobTest`: as they are; the background time the job asks for is
  a seam that throws `TransferForegroundRefused`, Android's
  `ForegroundServiceStartNotAllowedException`. iOS adds the progress an upload pass and a
  download pass report to the continued task they run in (`TransferProgress`), and its ticks
  while an upload pass waits for a preparation, on the `TestClock`.

Not portable: `PrepareServiceTest`'s `should start as mediaProcessing from API 35 and as dataSync
on API 34`. Background task time has no type (see Platform differences, Transfer jobs); iOS adds
`PrepareServiceTests`, for a start while the app is not visible, the shared time, a start the
system gives no time, the time running out (its passes stop and the reschedule is armed) and the
lock. nyx-android has no test of `TransferWorker` or `TransferNotifications`; iOS adds
`TransferWorkerTests` (the run in this process, no time, the back-off and the reschedule a
transient failure arms, the queued work taken back, a run the system ends, the lock, and on iOS
26 each direction's retry: its one phase, no preparation, its own back-off and its reset) and
`TransferNotificationsTests`. `MessageRepositoryImplAttachmentTest` tests `MessageRepositoryImpl`'s
send, resend and delete paths over the real `RoomOutgoingAttachments`, and is ported with the
message repository's tests in NyxDataTests (see Data, Message repository);
`RoomOutgoingAttachmentsTests` checks what it asks of `RoomOutgoingAttachments` on its own.
`PrePinInjectionGraphTest` checks Hilt's graph, which iOS has none of.
The composition root builds the loader, the players and the exports (`AppContainer`), and hands
the same players, memory cache and export directory to `TransferLockCleanup`, whose `onLocked()`
calls `AttachmentPlayers.releaseAll()`, `AttachmentMemoryCache.clear()` and
`ExportDirectory.sweep()` at the app lock, and the export directory to `TransferManager`, which
calls `ExportDirectory.empty()` after each PIN and at a logout; the process start calls
`ExportDirectory.emptyAtStart(_:)` (`AppContainer.startProcess()`). The chat and the viewer use
them (see Composition root, Attachment wiring and Camera and viewer). The screens present the
share sheet and the document picker through `ShareSheetExport` and `DocumentPickerExport`.

Cases of the view, decode and export layers ported another way:

- `IsolatedImageDecoderTest` is `HardenedImageDecoderTests`, against a stand-in for the decode
  where Android's has one for the service, on a `TestClock`. The names that speak of the service,
  its reply or its binding are worded for a decode on a worker of its own: "a JPEG goes through
  the decode and comes back as an image of the target size", "the pixels of a decode land in the
  image as they were encoded", "a refusal comes back as its failure and the next decode runs as
  the first did", "no image within 5 s is a timeout, the decode left running on its worker", "the
  next decode after a timeout runs at once on a worker of its own", "a caller that stops waiting
  gets a cancellation at once, its decode left on its worker", "the decode after a cancelled one
  runs at once instead of waiting behind the one still decoding", and "bytes that are neither
  JPEG nor PNG, a PNG thumbnail and a target out of range never reach the decode". Its "a header
  claiming more pixels than the request is a bad reply that ends the binding" is "an image decoded
  larger than the request is undecodable". iOS adds a decode just short of 5 s, an error
  reading the source, and the limit on workers alive at once: "a decode that finds two left
  behind still running starts once one of them ends" and "a decode that finds two left behind
  still running for 5 s is a timeout, its decode never started".
- `IsolatedImageDecoderServiceTest`: its decode cases are `ImageDecodeEngineTests`, on the engine
  itself, under their names but two: "a request the build does not know, or a target out of
  range, is a bad request" is "a target out of range is a bad request", as a Swift request holds
  no kind or format the build does not know, and "a small JPEG decodes to ARGB_8888 pixels scaled
  down to the target" is "a small JPEG decodes to 8-bit RGBA pixels scaled down to the target".
  Each refusal also checks that ImageIO never decoded. iOS adds DecoderProtocolTest's "a thumbnail
  reply wider than 128 px is a bad reply even inside a larger target", as "a thumbnail image wider
  than 128 px is undecodable even inside a larger target"; the wrong magic, as "bytes whose magic
  is not the format's are refused before their header is read"; and "an image is a bitmap the
  engine drew in sRGB, with nothing of the source but its pixels". The oversize headers, a JPEG's
  SOF and a PNG's IHDR over 16 384 px on a side or 50 MP, are written byte by byte (`TestJpeg`,
  `TestPng`).
- `DecoderProtocolTest`: "a target outside the caps is a bad request, and a thumbnail is JPEG
  only" and "the output fits the target, keeps the aspect ratio and never enlarges" are
  `DecodeRequestTests`. "a header claiming more pixels than the request asked for is a bad reply"
  and "a thumbnail reply wider than 128 px is a bad reply even inside a larger target" are the
  engine's check of its own output (above).
- `IsolatedImageDecoderDecoderTest` is `AttachmentImageDecoderTests`, under its names, the
  isolated decoder being a stand-in for `HardenedImageDecoder`.
- `AttachmentImageLoaderTest`: "an attachment request runs with the disk cache off and decodes in
  the isolated decoder" checks that the request's bytes, without their padding, went to the
  decoder's stand-in, as the loader has no disk cache to turn off. iOS adds a cached image scaled
  down, the item and its preview kept apart in the cache, and the app's loader decrypting an item
  of the real SQLCipher database and decoding it in the real `HardenedImageDecoder`.
- `NyxAttachmentFetcherTest` and `BlobDataSourceTest` are ported under their names. The data
  source's clock and sleep are closures the case drives, so no case waits on a timer.
- `AttachmentPlayerFactoryTest`, on real `AVPlayer`s with `FakeAudioSession` and a
  `NotificationCenter` of the test's own: "a player has video and audio renderers only" is "a
  player plays on this device only and picks no media selection by itself", as `AVPlayer` has no
  renderers to choose, and "no media session library is on the classpath" is "nothing publishes
  now-playing information" (`MPNowPlayingInfoCenter`). iOS adds a stored MP4 (`TestMedia`) played
  through the blob loader. `BlobResourceLoaderTests` are iOS's own.
- `ExportDirectoryTest`: the names that say `cacheDir export` or `export` say `tmp exports` or
  `exports`, and "on elapsedRealtime" is "on the continuous clock"; the random names are checked
  with a string pattern. iOS adds the protection and backup exclusion, and the picker's
  documents.
- `AttachmentExporterTest`: the document a save writes into is opened through a closure, which a
  case answers with a `RecordingOutput`, where Android's resolves a `content://` URI; the lock in
  the middle of a copy is the store's session check, which turns false after a number of checks.
- `AttachmentExportRepositoryImplTest` runs against `AttachmentExporting`, a stand-in for the
  exporter; Android's `IOException`s are a `CocoaError` and `DocumentUnavailableError`.
- `ExportFileProviderTest` is `ExportItemSourceTests`: each way of opening a copy is the item's
  file for no activity, AirDrop, Mail, Messages and Print. "should hold one root, cacheDir export"
  is "should hold one root, tmp exports under Application Support"; "should make a URI for a copy
  in export, by its random name" and "should make no URI for any other file of the app" say URL;
  "should serve nothing a process that died handed out, when a kept grant starts a new one" is
  "should serve nothing a process that ended handed out, once a new one starts", as iOS keeps no
  grant across processes; and "should empty export when it is created, at the start of a process,
  and nothing outside it" is "should empty exports at the start of a process, and nothing outside
  it". iOS adds the type identifier and the empty subject.
- `ExportIntentsTest` is `ExportShareSheetTests`, under its names: an intent's action, type and
  grant are the share sheet's activities left out and its one item of the claimed type, and the
  chooser is the share sheet with nothing left out. iOS adds when `ActivityShareSheetPresenter`
  takes the sheet for gone (an activity that completed, the sheet dismissed, a sheet UIKit does
  not present or one released without its callbacks, never an activity the user cancelled), and
  that it shows one sheet at a time. `DocumentPickerExportTests` are iOS's own, with
  `DocumentPickerPresenter`'s answers: the pick or cancel of the picker up only, one picker at a
  time, and no save for a picker gone or never shown without the user's answer.

Not portable, as iOS decodes in the app's own process and has no service, reply, link or binding
(see Platform differences, Image decoder isolation):

- `IsolatedImageDecoderTest`: "a header with another magic is a bad reply", "the service process
  dying fails the decode at once and unbinds it", "a reply pipe that closes before the header or
  the pixels are whole is a dead service", "a link that died while idle is replaced before the
  next decode", "a service that cannot be bound fails the decode as unavailable", and "the service
  is bound on the first decode, kept between decodes and unbound when idle".
- `IsolatedImageDecoderServiceTest`'s "the service binds as the decoder's interface", and the
  service as a service: its binder interface and its two decode paths.
- `DecoderProtocolTest`'s reply and parcel cases: "a pixel header is five big-endian ints that read
  back as written and pass its request", "a refusal header reads back as the refusal it carries",
  "a header with another magic is a bad reply", "a header with an unknown status is a bad reply",
  "a header cut short reads as nothing", "pixels cut short do not fill their buffer", "a request
  travels through a parcel", and "a request naming an unknown kind or format reads as nothing".
- `IsolatedProcessTest`, all three cases: no process name to read.
- `IsolatedImageDecoderDeviceTest`, instrumented: its isolated process case. Its decodes of a
  2 560 px JPEG, of a PNG with transparency and a JPEG thumbnail, and its refusal of a header over
  16 384 px are ported under their names in `IsolatedImageDecoderDeviceTests`, through the app's
  `HardenedImageDecoder()` on the simulator's ImageIO.

Not portable either, as iOS has no image library and no URI authority:
`AttachmentImageLoaderTest`'s "an attachment request that asks for the disk cache still runs
without it" and "other images keep the loader's defaults and never reach the isolated decoder"
(the loader has no disk cache and loads attachment images only), `NyxAttachmentFetcherTest`'s "a
request that allows Coil's disk cache gets no fetcher", `IsolatedImageDecoderDecoderTest`'s "a
source the attachment fetcher did not make is left to Coil's own decoders" (the decoder step takes
the fetcher's output only), and `ExportFileProviderTest`'s "should make the authority from the
package name".

## Components

The composables of `ui/components` that more than one screen uses, in
`Packages/NyxKit/Sources/NyxDesignSystem/Components`, with `OrgLogo` and `WhistleStatusChip` from
`ui/whistles/components`, which `ChatItem` draws. Each takes plain values and closures, or the
domain's model where Android's takes it (`RecentContact`, `MessageSearchResult`, `ChatFilter`,
`SearchFilter`), so the module depends on NyxDomain and NyxL10n; a row takes a view model of its
own (`ChatItemModel`, `ContactItemModel`), which `ChatItemModel(conversation:)` builds from a
`Conversation`. The Chats tab's search rows (`MessageSearchResultItem`, `PeopleSearchResult`,
`RecentContactsSection`, `SearchFilterButton`) are here too, though only `ChatsScreen` draws them,
beside the filter and the rows whose look they share, and so is `CreateGroupModal`, which the
app-wide modal host (`Navigation.kt`; NyxAppCore's `GlobalModalsView`) draws for the Chats tab's "New group". The header of the
four tabs is one component, `TabHeaderScaffold`: the title is large (36) at the top of the tab's list
and small (24) once it has been scrolled by what the header loses in height, the header lies over the
list, which keeps a top inset of the large height, and a list that does not scroll leaves it large.
A selection bar takes the title's place at the height the header stands at, and a title too wide for
its line is drawn smaller.
One screen uses
each of the rest, and each moves with its screen: `AcceptInvitationModal`, `GroupInviteModal` and
`InviteConnectionModal` (`Navigation.kt`), `BottomNavigation` (`MainScreen`), the last two in
NyxAppCore (see Composition root),
`ContactFilterButton` (`NewContactScreen`), and `NoPersonalizedLearning` (`ChatScreen`).
`ui/whistles/components`, which `ChatItem` draws. Each takes plain values and closures; a row takes
`ui/whistles/components`, which `ChatItem` draws; `WhistleBanner`,
`CloseWhistleConfirmationModal`, `ExternalLinkConfirmationModal` and `WhistleDefaults` from the same
folder and `whistleAttachmentWarningText` from `ui/whistles`, which the whistle screens and the
chat share; and `SettingsToggleRow` and `SettingsDefaults` from `ui/settings/components`, which the
Settings tab and the start whistle form share. Each takes plain values and closures; a row takes
a view model of its own (`ChatItemModel`, `ContactItemModel`), so the module depends on NyxL10n
only. One screen uses each of the rest, and each moves with its screen: `AcceptInvitationModal`,
`CreateGroupModal`, `GroupInviteModal` and `InviteConnectionModal` (`Navigation.kt`),
`BottomNavigation` (`MainScreen`), `ContactFilterButton`, `MessageSearchResultItem`,
`PeopleSearchResult`, `RecentContactsSection` and `SearchFilterButton` (`ChatsScreen`), and
`NoPersonalizedLearning` (`ChatScreen`). Of these, `ContactFilterButton` and the two invitation modals, `AcceptInvitationModal` and `GroupInviteModal`, are ported with the New Contact screen
(Contacts and invitations below), in NyxDesignSystem, where the app-wide modal host
(`GlobalModalsView`, see Composition root) finds the modals.

| Area | Android | iOS | Android tests | iOS tests |
|---|---|---|---|---|
| Buttons | `FlatButton.kt`, `GlassButton.kt` | `FlatButton.swift`, `GlassButton.swift`, `Support/MaterialButton.swift`, `Support/PressFeedback.swift` | | ColorCopyTests, ComponentTextStyleTests |
| PIN entry | `PinKeyboard.kt` (`pinKeypadMetrics`), `PinIndicators.kt` | `PinKeyboard.swift` (`PinKeyboardKey`, `PinKeypadMetrics`, `PinKeypadLayout`), `PinIndicators.swift`, `PinEntryBody.swift` (`PinEntryBody`, `PinHeader`, `PinStatusSlot`, the one body every PIN screen draws); `Support/ComposeColumn.swift`, which the PIN screens measure the keypad with | PinIndicatorsTest, PinKeyboardTest, PinSetupContentUiTest (see Keypad layout) | PinIndicatorsTests, PinKeyboardTests, PinKeypadMetricsTests, PinKeypadLayoutTests, PinEntryBodyTests, PinScreensLayoutTests |
| Modals | `BottomSheetModal.kt`, `InfoModal.kt`, `DeleteConfirmationModal.kt` (`getDeleteConfirmationType`), `ChatMenuModal.kt`, `ChatMenuItem.kt` | `BottomSheetModal.swift`, `InfoModal.swift`, `DeleteConfirmationModal.swift` (`DeleteConfirmationType(conversationType:status:)`), `ChatMenuModal.swift` (`ChatMenuModalAction`, whose `chatMenuAction` is the domain's `ChatMenuAction`; the Search entry, given by `onSearch`), `ChatMenuItem.swift`, `Support/BottomDialog.swift` | | ComponentModelTests, ChatsComponentModelTests |
| Create group | `CreateGroupModal.kt`, which `Navigation.kt` draws from `GlobalModalManager`'s `CreateGroupModalState` | `CreateGroupModal.swift`, its error an `L10nKey` where Android's is a `@StringRes`; the state that drives it and `createGroup()` are the app-wide modal host's (`GlobalModalManager`, see Composition root); its keyboard's Done does not create while a create runs (see Platform differences, Create group) | | CreateGroupModalTests, ComponentTextStyleTests |
| Banners | `ErrorBanner.kt`; the connection strip | `Banners.swift`, which speaks through `PoliteAnnouncement` (`Support/PoliteAnnouncement.swift`), the low-priority VoiceOver announcement Settings shares; the connection strip is a `WhistleBanner` that `AppRootView` draws from `AppBanner.connection` | | ComponentModelTests, BannerTests |
| Search | `SearchBar.kt` (`SearchBar`, `SearchHeader`, `SearchEmptyState`), `FilterButton.kt` (the `ChatFilter` overload and `getFilterDisplayNameRes`), `HighlightedText.kt` | `SearchBar.swift`, `FilterButton.swift` (`FilterButton(filter:isSelected:onClick:)`, `labelKey(_:)`), `HighlightedText.swift` (`HighlightMatcher`) | | HighlightMatcherTests, ChatsComponentModelTests |
| Chats search rows | `SearchFilterButton.kt` (`getStringResource`), `PeopleSearchResult.kt` (`buildHighlightedText`), `RecentContactsSection.kt`, `MessageSearchResultItem.kt` (`formatSearchResultTimestamp`), which the Chats tab's search draws | `SearchFilterButton.swift` (`labelKey(forDisplayNameKey:)`), `PeopleSearchResult.swift` (`nameSegments`, `highlightedName`), `RecentContactsSection.swift` (`RecentContactAvatar`), `MessageSearchResultItem.swift` (`snippetRuns`, `timestampText`); the matched part of a name is `NyxColors.nyxGradientBlue1` (`PeopleSearchResult.highlightColor`), where Android writes `Color(0xFF9D8CF2)` inline, a violet that read as purple on the dark screen; each recent contact also shows its name under its avatar, which Android does not | | ChatsComponentModelTests, PeopleSearchResultTests, MessageSearchResultItemTests, ColorCopyTests, ComponentTextStyleTests |
| Avatars, badges and marks | `AvatarImage.kt`, `BadgeCount.kt`, `GlowCheckmark.kt`, `OrgLogo.kt`, `WhistleStatusChip.kt` | `AvatarImage.swift`, `AvatarInitials.swift`, `BadgeCount.swift` (`BadgeCountFormat`), `GlowCheckmark.swift`, `SelectionMark.swift` (the fixed 24 point slot of every pick-one list), `OrgLogo.swift`, `WhistleStatusChip.swift` (`StatusChipKind`), `Support/RemoteImage.swift` | OrgInitialsTest | AvatarInitialsTests, OrgInitialsTests, SelectionMarkTests, ChoiceRowTests, BadgeCountTests, RemoteImageLoaderTests, ComponentModelTests |
| Rows | `ChatItem.kt`, `ContactItem.kt`; `ui/chats/ChatListPreview.kt` (`attachmentPreviewRes`, `groupPreviewSender`), which `ChatItem.kt` reads | `ChatItem.swift` (`ChatItemModel`), `ContactItem.swift` (`ContactItemModel`); `ChatListPreview.swift` (`ChatListPreview`, `ChatItemModel(conversation:leftMemberNames:wasRemovedFromGroup:)`), here rather than in FeatureChats, as the Chats and Whistles tabs both build their rows from a `Conversation` and a feature module does not see another | ChatListPreviewTest | ComponentModelTests, HighlightMatcherTests, ChatItemModelConversationTests, ChatListPreviewTests |
| Decoration and long text | `BlueMist.kt`, `ScrollableTextWithIndicator.kt` | `BlueMist.swift`, `ScrollableTextWithIndicator.swift` (`ScrollbarGeometry`) | | ScrollbarGeometryTests |
| Logo | the drawable `logo` (`res/drawable/logo.xml`), which the welcome and login screens draw | `NyxLogo.swift`, `Support/VectorPath.swift` (the drawables' `android:pathData`) | | VectorPathTests |
| Stroked drawables | the drawables `new_message` and `no_chats`, which the Chats tab's "+" button (`GlassButton`'s `iconRes`) and empty state draw | `Support/StrokedDrawable.swift` (`StrokedDrawable`, `StrokedDrawableView`); `GlassButton`'s `drawable:` | | StrokedDrawableTests |
| Line box | the line box Compose gives a text, half the extra height above the first line and half below the last | `Support/ComposeLineBox.swift` (`ComposeLineBox`, `nyxTextStyleInLineBox(_:)`), which the Chats tab, its rows and Settings' `settingsTextStyle(_:)` take | | ComposeLineBoxTests, SettingsScreenModelTests |
| Edge-to-edge spacing and modal blur | the spacers the onboarding and login screens measure from the screen's edge, and their `Modifier.blur(20.dp)` behind a modal | `Support/EdgeToEdge.swift` (`EdgeToEdge`, `ModalBlur`) | | EdgeToEdgeTests, ModalBlurTests |
| Language picker | `ui/welcome/components/LanguageSelectionModal.kt`, which the welcome and Settings screens draw | `LanguageSelectionModal.swift` (`Option`, `Matcher`, `LanguageItem`), which takes the languages as plain options and the search rule from its caller | | LanguageSelectionModalTests |
| Switch | Material 3's `Switch` and `SwitchDefaults.colors`, which the Settings toggle rows draw; Compose's `Color.compositeOver` | `MaterialSwitch.swift` (`MaterialSwitch`, `MaterialSwitchColors`, `NyxColor.compositeOver(_:)`) | | MaterialSwitchTests |
| Whistle components (F6) | `ui/whistles/components/WhistleBanner.kt`, `CloseWhistleConfirmationModal.kt`, `ExternalLinkConfirmationModal.kt`, `WhistleDefaults.kt`; `ui/whistles/WhistleAttachmentWarningText.kt` | `WhistleBanner` (`WhistleBannerTone`, `WhistleBannerAction`), `CloseWhistleConfirmationModal` and `ExternalLinkConfirmationModal` over `WhistleConfirmationDialog` (public, with a lines builder and `confirmEnabled`, for the attachment confirmations too) and `Support/BottomDialog.swift` (`WhistleConfirmationInput`, and the dialog's border), `WhistleDefaults`, `whistleAttachmentWarningText(_:)`; `OrgLogo.safeLogoURL(_:)`, the https rule the logo and the whistle rows share; the icons `openInNew`, `refresh` and `verified` join `MaterialIcon` | | WhistleComponentTests, WhistleAttachmentWarningTextTests |
| Biometrics device | `BiometricManager` and `BiometricPrompt`, which the biometrics and login screens call | `NyxDesignSystem/Biometrics/BiometricsDevice.swift` (`BiometricsDevice`, `LocalAuthenticationBiometricsDevice`, `BiometricAuthenticationStatus`, `BiometricPromptOutcome`), outside `Components` as it draws nothing | | LocalAuthenticationBiometricsDeviceTests |
| Contacts and invitations | `ContactFilterButton.kt`, `AcceptInvitationModal.kt`, `GroupInviteModal.kt` | `ContactFilterButton.swift`, `AcceptInvitationModal.swift`, `GroupInviteModal.swift`, and the sheet the two modals share, `Support/InvitationSheet.swift` (`InvitationSheet`, and `InvitationModalActions`, what their controls do); the avatar colours are `pastelBlue` and `pastelViolet` of the palette, with `onPastel` letters; the icon `refresh` joins `MaterialIcon` | | InvitationModalTests, MaterialIconTests |

## Screens

The screens of nyx-android's `ui/` that are ported, each in its feature module, and the view model
base they share, in `NyxDomain/ViewModel` (NyxLogic), which every feature module sees. A view model
is a `@MainActor @Observable final class` over `BaseViewModel`, with a `state` struct for Android's
`StateFlow` of the UI state, an `OperationState` for each of its `MutableStateFlow<OperationState>`
and a `ViewModelEvents` for each `SharedFlow` of one-shot events; it takes its use cases in `init`,
as `any UseCase` and `any NoParamsUseCase`, where Hilt injects the classes. A screen takes its view
model and the closures that move on, so the composition root builds both and owns the
navigation (`AppShell+Screens.swift`, `DestinationView`; see Composition root). Each screen draws with NyxDesignSystem and says its text with NyxL10n, and has a
`#Preview` of each state over a fake one. nyx-android paths are under
`app/src/main/java/com/nyx/nyxchat/ui`.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| View model base | `base/BaseViewModel.kt`; `error/ErrorHandler.kt` (`ErrorEvent`, `ErrorHandler`, `ErrorHandlerImpl`, `Throwable.toAppError()`); `common/ViewModelState.kt` (`OperationState`); `validation/ValidationRules.kt` (`ValidationResult`, `validatePin`); a view model's `MutableSharedFlow` of events | `BaseViewModel` (`launchWithErrorHandling`, `handleError`, `clearError`, `clear()`, `onCleared()`), `ErrorEvent`, `ErrorHandler`, `ErrorHandlerImpl`, `Error.toAppError()`, `OperationState`, `ValidationResult`, `ValidationRules`, `ViewModelEvents`; `KotlinText` and `CodeUnitKey`, the one copy of the Kotlin string rules the use cases, the repositories and the view models apply, and `KotlinException`, the plain exception the view models need from Kotlin | Done but `CommonUiState`, `validateDisplayName` and `validateMessage`, which no screen uses; `error/ErrorMessageConverter.kt` (`toBannerMessage`) is NyxAppCore's `BannerMessage`, beside the banner host (see Composition root) | ErrorMessageConverterTest (its three `toAppError` tests) | BaseViewModelTests, ViewModelEventsTests, ValidationRulesTests, KotlinTextTests |
| Welcome | `welcome/WelcomeViewModel.kt`, `WelcomeScreen.kt`, `components/LanguageSelectionModal.kt`, `components/SecurityFeatureCarousel.kt`; the drawables `logo` and `anonymous_avatar` | `WelcomeViewModel` (`WelcomeUiState`, `WelcomeDestination`), `WelcomeScreen`, `SecurityFeatureCarousel` (`CarouselAutoScroll`), in `FeatureOnboarding/Welcome`; `AnonymousAvatar` (`Support/OnboardingArtwork.swift`); `LanguageSelectionModal`, which Settings shares, `NyxLogo` and `VectorPath` in NyxDesignSystem | Done; the restore choice and the notice of a failed restore are the Backup section's (`WelcomeRestoreViewModel`, `WelcomeContent`'s "Restore or transfer from old phone") | WelcomeViewModelTest (`@Ignore`d there), WelcomeViewModelSetupTest | WelcomeViewModelTests, WelcomeViewModelSetupTests, WelcomeViewModelAppearTests, LanguageSelectionModalTests, WelcomeLayoutTests, EdgeToEdgeTests, CarouselAutoScrollTests, VectorPathTests |
| PIN setup | `pinsetup/PinSetupViewModel.kt`, `PinSetupScreen.kt`, `PinSetupContent.kt` | `PinSetupViewModel` (`PinSetupUiState`), `PinSetupScreen`, `PinSetupContent`, in `FeatureOnboarding/PinSetup` | Done; the PIN is saved once `RecoverInterruptedRestoreUseCase` has run, and `PostPinRouteViewModel` picks the next route (see Backup, Screens and wiring) | PinSetupViewModelTest | PinSetupViewModelTests, PinSetupContentTests |
| Change PIN (F10) | `pinsetup/ChangePinViewModel.kt`, `ChangePinScreen.kt` | `ChangePinViewModel` (`ChangePinStep`, `ChangePinError`, `ChangePinEvent`, `ChangePinUiState`), `ChangePinScreen`, public for FeatureSettings, in `FeatureOnboarding/PinSetup`; `ChangePinUseCase` conforms to `UseCase` | Done; the Settings row that opens it is FeatureSettings' (see Settings), and the navigation to it is NyxAppCore's (see Composition root) | ChangePinViewModelTest | ChangePinViewModelTests, PinSetupContentTests |
| Appearance | `appearance/AppearanceSetupScreen.kt`, `AppearanceViewModel.kt`, `AppearanceSettingsRow.kt`, `ThemeChoiceCards.kt` | `AppearanceSetupScreen` (`FeatureOnboarding/Appearance`), `AppearanceSettingsRow` (`FeatureSettings/Appearance`), `AppearanceViewModel` and `ThemeChoiceCards` (`NyxDesignSystem/Appearance`), over `ThemeModeStore` and `ThemeMode` (`NyxDomain/Appearance`) | Done (see Platform differences, Light mode) | AppearanceSetupScreenTest, ThemeChoiceCardsUiTest, ThemeModeUseCasesTest | AppearanceSetupScreenTests, AppearanceViewModelTests, SettingsScreenTests |
| Biometrics | `biometrics/BiometricsViewModel.kt`, `BiometricsScreen.kt`; the drawables `tabler_icon_fingerprint` and `tabler_icon_face_id` | `BiometricsViewModel` (`BiometricsUiState`), `BiometricsScreen` with the state of its own in `BiometricsScreenModel`, in `FeatureOnboarding/Biometrics`, over NyxDesignSystem's `BiometricsDevice` (`LocalAuthenticationBiometricsDevice`), the port for Android's `BiometricManager` and `BiometricPrompt`, which the login screen shares; `TablerIcon` (`Support/OnboardingArtwork.swift`) | Done | BiometricsViewModelTest | BiometricsViewModelTests, BiometricsScreenModelTests, LocalAuthenticationBiometricsDeviceTests, OnboardingArtworkTests |
| About you | `aboutyou/AboutYouViewModel.kt`, `AboutYouScreen.kt` | `AboutYouViewModel` (`AboutYouUiState`), `AboutYouScreen`, in `FeatureOnboarding/AboutYou` | Done | AboutYouViewModelTest | AboutYouViewModelTests, AboutYouContentTests |
| Terms and conditions | `termsandconditions/TermsAndConditionsViewModel.kt`, `TermsAndConditionsScreen.kt` | `TermsAndConditionsViewModel` (`TermsUiState`), `TermsAndConditionsScreen`, in `FeatureOnboarding/TermsAndConditions`; `SetupCompletionHandling`, the call it makes on `AuthenticationStateManager`; a session that does not start after setup shows `sessionStartFailed` and routes to the login (`ScreenNavigation.setupSessionFailed`), where Android's retry would run in the same process and fail the same way; the terms box takes what the header, the links under it and the actions leave, all three measured (Android's `TERMS_CHROME_HEIGHT` of 476 is the first guess here, `aroundTermsGuess`) | Done | TermsAndConditionsViewModelTest | TermsAndConditionsViewModelTests, TermsScreenTests (`linksToTheFullTexts`), TermsLayoutTests, LandscapeLayoutTests (`termsFinishIsReachable`) |
| Login (F2) | `login/LogInViewModel.kt`, `LogInScreen.kt`; the drawable `fingerprint` | `LogInViewModel` (`LogInUiState`), `LoginPads`, `LoginView` (`LoginGreeting`, `LoginBiometricPrompt`, `LoginModal`, `LoginSuccessHandoff`, `FingerprintIcon`), in `FeatureLock/Login`; `FeatureConstants` (NyxDomain), the constants of NyxFoundation the feature modules see | Done; the navigation to and from it is NyxAppCore's (see Composition root) | LogInViewModelTest | LogInViewModelTests, LoginViewTests |
| Security warning (F2) | `security/SecurityWarningDialog.kt`; the device integrity half of `AppViewModel` (`AppContent.kt`: `securityState`, `showSecurityWarning`, `checkSecurity`, `acknowledgeSecurityRisk`, `dismissSecurityWarning`) | `SecurityWarningDialog` (`SecurityWarningContent`, over `InfoModal`), `SecurityWarningViewModel`, in `FeatureLock/Security` | Done; a high or critical finding offers only "Exit App" on Android and no button on iOS, which cannot quit itself; the rest of `AppViewModel` (the network status and the version update) is NyxAppCore's `AppBannerViewModel`, and `AppRootView` draws the dialog over the app (see Composition root) | AppViewModelTest | SecurityWarningViewModelTests, SecurityWarningContentTests |
| Privacy cover (F2) | `MainActivity`'s `FLAG_SECURE` (`applyScreenCaptureProtection`), `security/SecureDialogWindow.kt` | `PrivacyCoverView`, `PrivacyCover`, the `privacyCover(isEnabled:)` modifier, in `FeatureLock/Security` | Done; the app's root (`AppRootView`) applies it while the "Screen security" switch is on (see Composition root); U30: a scene that resigns active covers at once and the cover comes down when the same scene is active again unless the phase or a capture says otherwise, and the share extension blanks its own view the same way (see Platform differences, Screen privacy) | | PrivacyCoverTests, ShareExtensionKeyFreeTests (`coversItselfWhenNotActive`) |
| App-switcher cover | `MainActivity`'s `FLAG_SECURE` | `PrivacyCoverWindow` (a window per scene above alerts, shown on `willDeactivate`, held down while system UI the app opened is up or closing (`OwnSystemUIPresence`), hidden on `didActivate` unless a capture covers), `ShareViewController`'s own cover | Done; see Platform differences, Screen privacy | | PrivacyCoverWindowTests, ShareExtensionKeyFreeTests |
| App lock observer (F2) | `security/AppLockObserver.kt` | `AppLockObserver` (`AppLockBackgrounding`), over the lifecycle port `AppLockLifecycleSource` (`AppLockLifecycleEvent`) and the store port `AppLockBackgroundStore` (`InMemoryAppLockBackgroundStore`), in `FeatureLock/Security` | Done; NyxAppCore adapts the app's lifecycle to the port (`ProcessAppLockLifecycle`), backs the store with a file (`FileAppLockBackgroundStore`) and starts the observer at the process start (see Composition root); the lock is deferred while a backup or a transfer holds `BackupWorkHold` (see Backup, Screens and wiring) | AppLockObserverTest, AppLockDeadlineTest (all but two) | AppLockObserverTests, AppLockDeadlineTests |
| Settings (F10) | `settings/SettingsViewModel.kt`, `SettingsUiState.kt` (`DisplayNameError`), `SettingsEvent.kt`, `SettingsScreen.kt` (`rememberSettingsBiometricPrompt`, the settings intents, `SettingsLoading`, `SettingsError`, `SettingsContent` and its sections) | `SettingsViewModel` (`SettingsSavedState`), `SettingsUiState` (`DisplayNameError`), `SettingsEvent`, `SettingsScreen` (`SettingsStateView`, `SettingsActions`, `SettingsEventRouter`, `SettingsPromptResult`, `SettingsResumeTracker`, `SettingsRenderPath`, `SettingsSecurityRow`, `SettingsBackupRow`, `SettingsPrivacyRow`, `SettingsCopy`, `SettingsAppVersion`), in FeatureSettings; the language picker is NyxDesignSystem's `LanguageSelectionModal`, the welcome screen's, and the enrolment prompt its `InfoModal`; the four security use cases it takes conform to `UseCase`, `NoParamsUseCase` and `NoParamsSyncUseCase` | Done; the tab's place in the tab bar, with its `bottomContentPadding` and `onModalStateChanged`, and the navigation to the change-PIN, terms, Create backup, Transfer and Tor screens are NyxAppCore's (`MainTabView`, see Composition root); the "Backup and transfer" section sits between Security and Privacy, as Android's, with its reminder row (`BackupReminderRow`, see Storage) and without Storage | SettingsViewModelTest | SettingsViewModelTests, SettingsScreenModelTests, SettingsEventRouterTests, SettingsResumeTrackerTests, SettingsPromptResultTests |
| Settings components (F10) | `settings/components/ProfileCard.kt`, `SettingsSection.kt`, `SettingsRow.kt`, `SettingsToggleRow.kt`, `LockTimeoutModal.kt`, `SettingsDefaults.kt` | `ProfileCard`, `SettingsSection` (`SettingsSectionDivider`), `SettingsRow`, `LockTimeoutModal` (`LockTimeoutItem`, `AppLockTimeout.labelKey`), `settingsTextStyle(_:)` (`SettingsLineBox`, NyxDesignSystem's `ComposeLineBox`), in `FeatureSettings/Components`; `SettingsToggleRow`, `SettingsRowText` (the label and the paragraph under it, which both rows draw, `SettingsDefaults.supportingTextSpacing` apart, where Android has none) and `SettingsDefaults`, public in NyxDesignSystem, as the start whistle form shares them (see Components); the profile card's two editor buttons sit together at the trailing edge (`ProfileCard.editControlsSpacing`, 0), the field taking the rest; the toggle row's switch is NyxDesignSystem's `MaterialSwitch`, and the profile card speaks through its `PoliteAnnouncement`; the icons `close`, `edit` and `keyboardArrowRight` join `MaterialIcon` | Done | | SettingsComponentModelTests, MaterialSwitchTests, MaterialIconTests, ProfileCardLayoutTests, SettingsRowTextTests |
| Terms view (F10) | `settings/TermsViewScreen.kt` | `TermsViewScreen`, in FeatureSettings, over onboarding's copy (`terms_content`), NyxDesignSystem's `ScrollableTextWithIndicator` and `TermsLinks` under the text | Done; the navigation to it is NyxAppCore's (see Composition root) | | TermsViewScreenTests (`linksToTheFullTexts`) |
| Terms links | `termsandconditions/TermsLinks.kt`, `AppConstants.Site`, the strings `terms_content`, `terms_link_full`, `terms_link_privacy` and `site_language` | `TermsLinks`, in NyxDesignSystem so that onboarding's terms and Settings' terms both take it, and `AppConstants.Site.baseURL`; the address is `<base>/<site_language>/<terms or privacy>/`, always with the language segment, English included, and the language is the text's `site_language`, not the system's locale. A tap opens the page through SwiftUI's `openURL`; one no app takes shows `chat_link_no_app` as a toast over the links, where Android's is at the bottom of the window. `ViewThatFits` stands for `FlowRow`: the two links side by side where they fit, one under the other where they do not, a label too long for the row wrapping in its own line | Done | TermsLinksTest, LandscapeLayoutUiTest (the terms links wrapping case) | TermsLinksTests, TermsStringsTests |
| Chats (F4) | `chats/ChatsViewModel.kt` (`ChatsUiState`), `ChatsScreen.kt` (`HeaderSection`, `FiltersSection`, `SearchFiltersSection`, `ConversationsSection`, `PeopleSearchResultsSection`, `MessageSearchResultsSection`, `EmptyStateSection`), `components/NewChatChooserSheet.kt` (`NewChatChooserContent`, `ChooserRow`) | `ChatsViewModel`, `ChatsUiState`, `ChatsEvent`, `ChatsScreen` (`ChatsStateView`, `ChatsActions`, `ChatsEventRouter`, `ChatsContentPath`, `ChatsTextStyles`, `ChatsLayout`, `FiltersSection`, `SearchFiltersSection`, `ConversationsSection`, `PeopleSearchResultsSection`, `MessageSearchResultsSection`, `ChatsEmptyState`, `ChatsSpinner`; `HeaderSection` is NyxDesignSystem's `TabHeaderScaffold`), `NewChatChooserSheet` (`NewChatChooserContent`, `ChooserRow`) and `NewConversationRoutes` (`NewConversationRoute`: the four choices' routes and the Note to self's double-tap guard, shared by both tabs' view models), in NyxDesignSystem, as the Whistles tab opens the same sheet from its "+" and no feature sees a sibling (see Platform differences, New chat sheet), over NyxDesignSystem's rows, modals and search rows (see Components); the search, conversation and group use cases it takes conform to `UseCase` and `NoParamsUseCase`, `SetConversationMutedUseCase` with `Params`; the icons `group` and `campaign` join `MaterialIcon` | Done; the tab's place in the tab bar, with its `bottomContentPadding` and `onModalStateChanged`, the chat it opens, the new-contact flow and the app-wide create-group modal's host (`GlobalModalManager`, whose `GlobalModalsView` draws NyxDesignSystem's `CreateGroupModal`) are NyxAppCore's (see Composition root) | ChatsViewModelTest, ChatListPreviewTest | ChatsViewModelTests, ChatsViewModelPortTests, ChatsScreenModelTests, ChatListPreviewTests, FeatureDependenciesTests, NewChatChooserSheetTests, ChatsSearchIntegrationTests, ChatsTabHeaderTests, TabHeaderTests |
| New Contact (F3) | `newcontact/NewContactViewModel.kt`, `NewContactUiState.kt`, `NewContactScreen.kt` | `NewContactViewModel` (`NewContactEvent`), `NewContactUiState`, `NewContactScreen`, in `FeatureContacts/NewContact`; its tabs are NyxDesignSystem's `ContactFilterButton` and its rows its `ContactItem` | Done; the navigation to it, back and into the chat Start makes are NyxAppCore's (see Composition root), through `onBack` and `onOpenChat`; a waiting invite link (the `PendingInviteStore`) switches it to the Scan code tab, and `AppShell.openInviteScreenIfNeeded()` opens it for one (see Platform differences, Invite links) | NewContactViewModelTest | NewContactViewModelTests |
| Scan code (F3) | `qrscan/QrScanViewModel.kt`, `QrScanUiState.kt` (`ScannedQrData`), `QrScanSection.kt`, `CameraPreview.kt` | `QrScanViewModel`, `QrScanUiState` (`ScannedQrData`, `QrScanError`, `LinkConfirm`), `QrScanSection`, `PickedQrImage` (the photo picker's PNG or JPEG bytes), in `FeatureContacts/QrScan`; "Add <name>?" for an invite link is `InviteLinkConfirmationModal` (`FeatureContacts/Invite`), over `WhistleConfirmationDialog`, which `NewContactScreen` draws above the tabs; the camera behind the `QrCodeCamera` seam: `AVQrCodeCamera` and `QrCameraPreview` (`CameraPreview.swift`), and `QrCameraController`, when it runs and where its codes go | Done; the invite modal it asks for (`showInviteModal`), whether a modal is up and whether the app is locked come from NyxAppCore's `AppShell`, which holds `GlobalModalManager` (see Composition root); the camera on a device is on the device checklist | QrScanViewModelTest (all but three and `scanning with no mediator origin configured generates no DID and reports it`; see below and Not ported in the invite link port) | QrScanViewModelTests, QrScanSectionTests, QrCameraControllerTests |
| Generate code (F3) | `qrgenerate/QrGenerateViewModel.kt`, `QrGenerateUiState.kt`, `QrGenerateSection.kt` | `QrGenerateViewModel`, `QrGenerateUiState` (`qrData`, `linkToShare`, `imageToShare`), `QrGenerateSection` (two buttons that mark the code exported through `MarkInviteExportedUseCase` and only then raise the share sheet, `ActivitySheet` in NyxDesignSystem), in `FeatureContacts/QrGenerate`; a screenshot of the code marks it exported like a share; a code the user did not share is regenerated when a scan of it verifies a contact; the code is a `CGImage` where Android's is a `Bitmap` | Done; the banner that shows `QrErrorProvider`'s messages is NyxAppCore's `AppBannerViewModel` (see Composition root) | QrGenerateViewModelTest, QrGenerateInviteShareTest (see Not ported in the invite link port) | QrGenerateViewModelTests, QrGenerateInviteShareTests (the code is marked before any share or after a screenshot, an unmarked one never leaves, a burned one is replaced) |
| Contact info and verification link | `contactinfo/ContactInfoViewModel.kt`, `ContactInfoSheet.kt`, `VerifyLinkViewModel.kt`, `VerifyLinkHost.kt`; `domain/control/ContactSecurity.kt`, `usecase/ContactSecurityUseCases.kt`, `ScanIntake.kt`; `domain/invite/PendingVerifyLinkStore.kt`, `usecase/MarkInviteExportedUseCase.kt`, `PrepareScanVerificationUseCase.kt`; `data/repository/ContactVerificationRepositoryImpl.kt`; `ChatMenuModal.kt` | `ContactInfoViewModel`, `ContactInfoSheet`, `VerifyLinkViewModel`, `VerifyLinkSheet` (FeatureChat/ContactInfo); `ContactSecurity`, `VerifiedContact`, `LinkMatch`, `ScanIntake`, `VerifiedVia`, the use cases and `ContactVerificationRepository` (NyxDomain), `PendingVerifyLinkStore`; `ContactVerificationRepositoryImpl` (NyxData/Contact); the chat menu's Contact info entry (`ChatMenuModal`); the sheet slot `ChatScreenSlots.contactInfo`, filled by `AppShell.contactInfoSlot`, and the link sheet hosted by `AppRootView` past the PIN only (`AppShell.verifyLinkViewModel`) | Done, no schema change. A first contact made with the camera on a code that never left the screen verifies both sides (the inviter's accept says `shown`, the scanner verifies only when its intake was the camera); a link, an image or an exported code does not. A later scan of a known contact's code verifies silently through a CONFIRM row of the control outbox, bound to the scan DID. The mark shows in the contact sheet only, and no text says an identity changed. A verification link opens through the Universal Link only, and is refused in every link-open path of a chat (the bubble, the preview card, the Links tab) and in the share target (`StagedShareIntake` drops a text that holds one and, when nothing else is left, shows `share_error_cannot_share` as Android's `ShareOutcome.Refused` does; the extension itself cannot link NyxProtocol). A code that verified a contact is regenerated at once (`contactVerified`), and the toast `invite_contact_verified` shows. The association file of the invite host must list `/v` beside `/i` (see Platform differences, Invite links) | ContactInfoViewModelTest, VerifyLinkViewModelTest, VerificationSurfacesTest, InviteLinkIntakeTest, QrGenerateInviteShareTest, ScanVerificationUseCasesTest | ContactInfoViewModelTests, VerifyLinkViewModelTests, VerificationSurfacesTests, ContactVerificationRepositoryImplTests, InviteLinkIntakeTests, InviteLinkShellTests, QrGenerateInviteShareTests, ChatLinksTests, StagedShareIntakeTests, ContactVerificationCodecsTests, ScanVerificationUseCasesTests |
| Share to (F4.1) | `share/ShareTargetViewModel.kt` (`ShareTargetUiState`, `ShareTargetEvent`), `ShareTargetScreen.kt` (`ShareTargetContent`); `domain/share/PendingShareStore.kt`, `model/SharedContent.kt`, `usecase/FilterShareTargetsUseCase.kt`; `ChatViewModel.onSharedIn` | `ShareTargetViewModel` (`ShareTargetUiState`, `ShareTargetEvent`), `ShareTargetScreen` (`ShareTargetContent`, `Path`, `Entry`, `NoTargets`), in `FeatureChats/Share`, over the Chats tab's search bar and `ChatItem`; `PendingShareStore`, `SharedContent` and `FilterShareTargetsUseCase` in `NyxDomain/Share`; `ChatViewModel.onSharedIn` (FeatureChat, the one place the chat changes) | Done; the picker's route (`share_target`), its gate (`ShareTargetGate`) and the chat that takes the share are NyxAppCore's (see Composition root and Platform differences, Share to Nyx) | ShareTargetViewModelTest, ShareTargetContentUiTest | ShareTargetViewModelTests, ShareTargetScreenModelTests |
| Whistles tab (F6) | `whistles/WhistlesViewModel.kt` (`WhistlesUiState`), `WhistlesScreen.kt` (`HeaderSection`, `WhistlesListSection`, `EmptyStateSection`), `WhistleError.kt` | `WhistlesViewModel` (`WhistlesUiState`, `WhistlesEvent`; the "+" opens NyxDesignSystem's `NewChatChooserSheet`, see Platform differences, New chat sheet), `WhistlesScreen` (`WhistlesContent`, `WhistlesList`, `WhistlesEmptyState`, `WhistlesRenderPath`; `HeaderSection` is NyxDesignSystem's `TabHeaderScaffold`), `WhistleRow`, the row `ChatItem` draws of a whistle, and `WhistleError`, in FeatureWhistles; `Support/SearchQueryDebounce.swift`, the 300 ms pause the tab and the directory share; `Components/WhistleSpinner.swift` and `WhistleGlassCard.swift`, the spinner and the glass card every whistle screen draws, where Android repeats them inline | Done; the tab's place in the tab bar and the navigation into the chat and the directory are NyxAppCore's (see Composition root) | WhistlesViewModelTest | WhistlesViewModelTests, WhistleScreenModelTests, WhistlesTabHeaderTests |
| Organisation directory (F6) | `whistles/directory/OrgDirectoryViewModel.kt`, `OrgDirectoryUiState.kt` (`OrgListItemUi`), `OrgDirectoryScreen.kt` (`OrgDirectoryContent`, `DirectoryHeader`, `DirectorySearchField`, `CategoryChips`, `LanguageChips`, `DirectoryBanner`, `OrganizationList`, `DirectoryLoading`, `DirectoryError`, `DirectoryEmpty`, `DirectoryNoMatches`), `OrgDirectoryScreenPreview.kt`; `whistles/components/OrgListItem.kt` (`VerifiedBadge`), `OrgListItemPreview.kt`, `WhistleFilterChip.kt` | `OrgDirectoryViewModel` (`OrgDirectoryEvent`), `OrgDirectoryUiState` (`OrgListItemUi`), `OrgDirectoryScreen` (`OrgDirectoryContent`, `OrgDirectoryRenderPath`, `DirectoryBannerModel`, `FilterChipRow` and the sections Android names), `OrgListItem` (`VerifiedBadge`), `WhistleFilterChip`, in FeatureWhistles; the previews are `#Preview`s beside each view | Done; the navigation into the detail is NyxAppCore's (see Composition root) | OrgDirectoryViewModelTest | OrgDirectoryViewModelTests, WhistleScreenModelTests |
| Organisation detail (F6) | `whistles/directory/OrgDetailViewModel.kt`, `OrgDetailUiState.kt` (`OrgDetailUi`), `OrgDetailScreen.kt` (`OrgDetailContent`, `DetailHeader`, `DetailLoading`, `DetailError`, `DetailBody`, `OrganizationIdentity`, `DetailSection`, `ExternalLinkRow`, `StartWhistleFooter`), `OrgDetailScreenPreview.kt`, `OrgVerification.kt` | `OrgDetailViewModel` (`OrgDetailEvent`), `OrgDetailUiState` (`OrgDetailUi`), `OrgDetailScreen` (`OrgDetailContent`, `OrgDetailRenderPath`, `OrgDetailLines`, `ExternalLinkOpener`, `BackHeader` and the sections Android names), `OrgVerificationMethod`, `OrgVerificationDay` and the readers of `OrgVerification.swift` (`ISOTimestamp`), in FeatureWhistles; `Support/ExternalLink.swift`, the https rule the links share; `Support/LanguageDisplayName.swift` | Done; the navigation into the form is NyxAppCore's (see Composition root) | OrgDetailViewModelTest, OrgVerificationTest | OrgDetailViewModelTests, OrgVerificationTests, WhistleScreenModelTests |
| Start a whistle (F6) | `whistles/start/StartWhistleViewModel.kt`, `StartWhistleUiState.kt` (`StartWhistleValidation`), `StartWhistleScreen.kt` (`StartWhistleContent`, `StartWhistleHeader`, `StartWhistleLoading`, `StartWhistleLoadError`, `StartWhistleForm`, `AnonymityNotice`, `MessageField`, `LanguageRow`, `SendFooter`), `StartWhistleScreenPreview.kt` | `StartWhistleViewModel` (`StartWhistleEvent`), `StartWhistleUiState` (`StartWhistleValidation`), `StartWhistleScreen` (`StartWhistleContent`, `StartWhistleRenderPath`, `StartWhistleTexts` and the sections Android names), in FeatureWhistles; the language row is NyxDesignSystem's `SettingsToggleRow` | Done; the navigation into the new chat, which clears the directory, the detail and the form off the stack, is NyxAppCore's (see Composition root) | StartWhistleViewModelTest | StartWhistleViewModelTests, WhistleScreenModelTests |
| Chat (F4, F5) | `chat/ChatViewModel.kt` (`ChatUiState`, `GroupMemberUi`), `ChatScreen.kt` (`ChatHeader`, `MessagesContent`, `MessageInputSection`, `ComposerLimitFooter`, `ComposerHintFooter`, `composerGlass`, `LoadingContent`, `ErrorContent`), `ChatRows.kt`, `WhistleConfirmation.kt`, `PendingAttachment.kt`, `PendingVoiceNote.kt` | `ChatViewModel` (`ChatEvent`), `ChatUiState` (`GroupMemberUi`), `ChatScreen` (`ChatScreenSlots`; the private `ChatLoadingContent`, `ChatErrorContent`; `chatMenuAction`, `chatMenuLeaveGroup`), `ChatHeader`, `ChatMessageList` (`ChatListScrolling`) and `ChatComposer` (`ComposerLimitFooter`, `ComposerHintFooter`, `composerGlass()`), each in a file of its own, `buildChatRows` (`ChatRow`, `mediaSummary`, `isOwnMessage`, `startsNewRun`), `WhistleConfirmation` (`whistleConfirmationsFor`), `PendingAttachment` (`AttachmentOrigin`), `PendingVoiceNote`, `ChatSearch` (`matches`, `matchRanges`, `findMatchingIds`, `findMatchingIdsIn`) and `ChatSearchHeader` and `ChatSearchNavigationBar` (`ChatSearchBar.swift`), the in-conversation search (see Platform differences, In-conversation search), `MessageBodyText`, the text of a bubble with its matches marked, and `MediaSummary`, the tiles of an attachment message, in FeatureChat, which also imports NyxFoundation and NyxProtocol for the domain's refusals, the caption limit and the attachment kinds | Done, with the attachment half (see Chat attachments below); the navigation to and from it is NyxAppCore's (see Composition root) | ChatViewModelTest, ChatViewModelAttachmentsTest, ChatViewModelVoiceNotesTest, ChatViewModelWhistleAttachmentsTest, ChatRowsTest, ChatUiStateTest, WhistleConfirmationTest, ChatSearchTest | ChatViewModelTests, ChatViewModelAttachmentsTests, ChatViewModelVoiceNotesTests, ChatViewModelWhistleAttachmentsTests, ChatRowsTests, ChatUiStateTests, WhistleConfirmationTests, ChatListScrollingTests, ChatViewModelWindowTests, ChatListWindowingTests, ChatRowViewportTests, ChatSearchTests, ChatViewModelSearchTests, MessageItemTests |
| Swipe to reply (F4) | `chat/components/SwipeToReply.kt` (`swipeToReply`, `SwipeToReplyDefaults`), `QuoteBlock.kt` (`QuoteBlock`, `QuotedContent`), `ReplyBar.kt`, `ChatRows.kt` (`QuoteUi`, `quoteOf`), `ChatViewModel` (`startReply`, `cancelReply`, `olderQuotedIds`), `ChatScreen.kt` (`quoteAuthorOf`) | `SwipeToReply` (`swipeToReply(_:)`, `SwipeToReplyDrag`, `SwipeToReplyDefaults`: 72 maximum, 56 threshold, a 24 arrow, as Android), `QuoteBlock`, `QuotedContent`, `ReplyBar`, `ChatGlyph.reply`, `composerGlass(cornerRadius:)`, `QuoteUi`, `quoteOf`, `ChatViewModel.startReply(_:)`, `cancelReply()`, `ChatUiState.replyingTo`, `olderQuotedIds`, `canReply`, `quoteAuthorOf(_:state:)`, `replyAuthorOf(_:state:)` (FeatureChat). A horizontal `DragGesture` in a simultaneous gesture on the row, so the list's vertical scroll and a tile's long press keep working: a touch that starts more up and down than across is left to the scroll, the content follows the finger towards the end of the line (mirrored in a right-to-left layout), an arrow fades in behind it, passing the threshold gives one impact tick (`sensoryFeedback`), and a lift past it replies; a "Reply" accessibility action does the same without the gesture, on the row (a text row is one element) or on a container with the time (a bubble with tiles or a tappable quote). The bar sits on the composer's glass above the field, and its X reads "Cancel reply". A quote of an original that is stored is a button that jumps to it, through `jumpToMessage`, growing the window to an original older than it; one that is deleted is not | Done | SwipeToReplyUiTest, ChatViewModelTest (Replies), ChatRowsTest (quotes) | SwipeToReplyTests, ChatViewModelReplyTests, ChatRowsTests, ChatViewModelAttachmentsTests (`should clear a pending reply when attachments are sent, sending no quote with them`), ChatViewModelVoiceNotesTests (`should clear a pending reply when the voice note is sent`), ChatGlyphTests |
| Chat components (F4, F5) | `chat/components/MessageItem.kt` (`OwnMessageRow`, `OtherMessageRow`, `MessageStatusIcon`, `RetryAffordance`, `SystemMessageItem`, `DateSeparator`, `formatMessageTime`, `formatMessageDate`), `MessageItemDefaults.kt`, `ChatStatusBanner.kt`, `GroupMembersSheet.kt` (`GroupMembersSheetContent`, `MemberRow`, `AddMembersRow`), `LeaveGroupConfirmationModal.kt` (`LeaveGroupConfirmationContent`), `RemoveGroupMemberConfirmationModal.kt` (`RemoveGroupMemberConfirmationContent`) | `OwnMessageRow`, `OtherMessageRow`, `MessageStatusIcon`, `RetryAffordance`, `SystemMessageItem`, `DateSeparator` (`MessageItem.swift`), `formatMessageTime`, `formatMessageDate` (`MessageFormatting.swift`), `MessageItemDefaults`, `ChatStatusBanner` (`ChatStatusBannerContent`), `GroupMembersSheet` (`GroupMembersSheetContent`, `GroupMemberRowModel`), `LeaveGroupConfirmationModal` and `RemoveGroupMemberConfirmationModal` over `GroupConfirmationModal` (`GroupConfirmationTexts`, `GroupConfirmationContent`), and `ChatGlyph`, the screen's SF Symbols, in `FeatureChat/Components` | Done | LeaveGroupUiTest, RemoveGroupMemberUiTest (see below) | LeaveGroupUiTests, RemoveGroupMemberUiTests, ComponentModelTests (the menu's two cases), MessageItemTests (iOS-only: the status mark, Platform differences, Chat status icon, the notice's spoken text and its place), ChatRowsTests and ChatUiStateTests (the encryption notice row), ChatGlyphTests (iOS-only: every glyph names a symbol that exists) |
| Chat links and previews (F4) | `chat/LinkDetector.kt` (`TextLink`, `links`, `firstHttpsUrl`, `hostOf`, `displayUrl`, `hostRange`), `chat/LinkPreviewDraft.kt`, `chat/LinkOpener.kt`, `chat/ChatRows.kt` (`LinkPreviewUi`, `previewOf`), `chat/components/LinkPreviewCard.kt` (with the domain-only card of a whistle thread), `ComposerLinkPreview.kt`, `LinkConfirmModal.kt`, `MessageBodyText`'s links, `ChatViewModel`'s `onDraftChangedForLinkPreview`, `dismissLinkPreview` and the send of a preview | `LinkDetector` (ICU through `NSRegularExpression`: `[Hh][Tt][Tt][Pp][Ss]?` for the case-insensitive scheme, an explicit `[ \t\n\x{0B}\f\r]` for Java's `\s`; every offset a UTF-16 unit), `LinkPreviewDraft`, `LinkOpener`, `LinkTapAction` and `LinkTag` (`ChatLinks.swift`), `LinkPreviewUi` and `previewOf` (`ChatRows.swift`), `LinkPreviewCard` (the card, over `AttachmentImage` keyed by the message id, and the private `DomainCard`), `ComposerLinkPreview`, `LinkConfirmModal` (`LinkConfirmContent`, `addressWithBoldHost`) in FeatureChat, `MessageBodyText` with its links, `ChatViewModel`'s debounce of 600 ms on its injected clock and `ChatUiState.composerLinkPreview` | Done | LinkDetectorTest, LinkTextUiTest (see Platform differences, Link previews), ChatRowsTest, ChatViewModelTest | LinkDetectorTests, ChatLinksTests, ChatRowsTests, ChatViewModelLinkPreviewTests, ChatUiStateTests |
| Chat attachments (F4, F7) | `chat/AttachmentUi.kt` (`AttachmentUi`, `AttachmentAction`, `AttachmentStatus`, `MediaSummary`, `Attachment.toAttachmentUi`, `fitsKind`, `fitWaveform`, `formatPlaybackTime`), `AttachmentPlaybackController.kt` (`PlaybackUi`), `AttachmentExportController.kt` (`ExportMenuUi`, `ExportConfirmationUi`, `ExportSaveRequest`, `ExportHandoffContracts`, `ExportLaunch`, `AttachmentExportUi`), `AttachmentExportHost.kt` (`SaveDocumentContract`), `MicrophoneRefusal.kt` (`microphoneRefusalOf`, `openAppDetailsSettings`) | In NyxDesignSystem's `Attachments`, which the attachment viewer (S12.8) shares: `AttachmentUi` (`AttachmentAction`, `AttachmentStatus`, `toAttachmentUi`, `fitsKind`, `fitWaveform`, `formatPlaybackTime`), `AttachmentPlaybackController` (`PlaybackUi`, and Media3's `Player` as `AttachmentMediaPlayer`, `AttachmentPlayerState` and `AttachmentMediaPlayerListener`, over an `AVPlayer` in `AVAttachmentMediaPlayer`), `AttachmentExportController` (`ExportMenuUi`, `ExportConfirmationUi`, `ExportSaveRequest`, `ExportLaunch`, `AttachmentExportUi`), `AttachmentExportHost` (`AttachmentExportHostDriver`, and `AttachmentExportLauncher` in place of the two contracts), `AttachmentImage` over the environment's `attachmentImageLoader`, `attachmentStatusText`, `attachmentStatusIsFailure`, `imageFailure` and `formatShortFileSize` (`AttachmentTexts.swift`); in FeatureChat's `Attachments`: `MicrophoneRefusal` (`microphoneRefusalOf`; `MicrophoneGate`, the half nyx-android keeps in `ChatScreen`, over NyxDesignSystem's `MicrophonePermission` port, which the camera shares) and the attach sheet's pickers (`AttachmentPickerRequest`, `AttachmentPicking`, `AttachmentPickStaging`, `SystemAttachmentPicking`, `AttachmentPickerSheet`) | Done; the composition root wires the pickers' staging, the same into the pickers and the chat's view model, the microphone permission, the export launcher over `ShareSheetExport` and `DocumentPickerExport`, and the image loader | AttachmentUiTest, AttachmentPlaybackControllerTest, AttachmentExportControllerTest, AttachmentExportHostTest (all but one), MicrophoneRefusalTest (all but one; see below) | AttachmentUiTests, AttachmentPlaybackControllerTests, AttachmentExportControllerTests, AttachmentExportHostTests, MicrophoneRefusalTests (and iOS-only cases of `MicrophoneGate`), AttachmentPickerTests and AVAttachmentMediaPlayerTests (iOS-only) |
| Chat attachment components (F4, F7) | `chat/components/AttachButton.kt`, `AttachmentBubble.kt` (`AttachmentItems`, `sendFailureText`, `statusText`, `CancelAffordance`, `imageFailure`), `AttachmentBubbleDefaults.kt`, `AttachmentDefaults.kt`, `AttachmentExportSheet.kt` (`AttachmentExportSheetContent`, `exportMenuTitle`), `AttachmentSelectionStrip.kt`, `AttachSheet.kt` (`AttachSheetContent`), `ExportConfirmationLines.kt`, `ExportConfirmationModal.kt` (`ExportConfirmationContent`), `ExportPreparingIndicator.kt`, `VoiceRecordButton.kt` (`slideToCancelProgress`), `VoiceRecordingIndicator.kt`, `WhistleAttachmentWarningModal.kt` (`WhistleAttachmentWarningContent`); `chat/ChatScreen.kt`'s attachment half (the composer's attach control, strip, recorder, footers and pickers, the camera, the export host) | In FeatureChat's `Attachments`: `AttachButton`, `AttachmentItems` (`AttachmentTileModel`, `TileGestures`, `fileMeta`, `sendFailureText`, `CancelAffordance`), `AttachmentSelectionStrip` (`SelectionStripModel`), `AttachSheet` (`AttachSheetContent`), `VoiceRecordButton` (`VoiceHoldGesture`, `slideToCancelProgress`), `VoiceRecordingIndicator`, `WhistleAttachmentWarningModal` (`WhistleAttachmentWarningContent`, `WhistleWarningSheetModel`, `WhistleConfirmArming`); in NyxDesignSystem's `Attachments`: `AttachmentDefaults` and `AttachmentBubbleDefaults` (public, for the viewer), `AttachmentExportSheet` (`AttachmentExportSheetContent`, `ExportMenuEntry`, `exportMenuTitle`), `exportConfirmationLines`, `ExportConfirmationModal` (`exportConfirmationTitle`), and `ExportPreparingIndicator`; the export confirmation and the whistle warnings are drawn by NyxDesignSystem's `WhistleConfirmationDialog`, the one confirmation sheet the whistle confirmations use too; in `ChatScreen`: `ChatComposerActions`, `ComposerVoiceHint` and `ComposerHintFooter` | Done | AttachButtonTest, AttachmentExportUiTest, AttachSheetTest, ExportConfirmationLinesTest, VoiceRecordButtonTest (all but one; see below), WhistleAttachmentUiTest | AttachButtonTests, AttachmentExportUiTests, AttachSheetTests, ExportConfirmationLinesTests, VoiceRecordButtonTests, WhistleAttachmentUiTests |
| Camera (F4, F7) | `camera/PhotoCaptureScreen.kt` (`PhotoCaptureScreen`, `CameraContent`, `ImageProxy.jpegBytes`, `PhotoCaptureControls`, `CameraModeSwitch`, `CameraModeChip`, `RecordingTime`, `WithoutSoundLine`, `ShutterButton`, `RecordButton`, `PermissionRefusedContent`), `VideoRecordingController.kt` (`CameraMode`, `VideoRecordingState`, `RecorderCommand`, `RecordingEnd`), `MicrophoneAccess.kt` (`rememberMicrophoneAccess`, `hasAudioPermission`), `PhotoCaptureScreenPreview.kt`; CameraX's `ImageCapture`, `VideoCapture` and `Recorder` | In FeatureCamera: `VideoRecordingController` (`CameraMode`, `VideoRecordingState`, `RecorderCommand`, `RecordingEnd`) and `MicrophoneAccess` (internal, as NyxAttachments' public `MicrophoneAccess` port has the name), member by member; `PhotoCaptureScreen` (`CameraContent`, `CameraPreview`, `PhotoCaptureControls`, `CameraModeSwitch`, `RecordingTime`, `WithoutSoundLine`, `ShutterButton`, `RecordButton`, `PermissionRefusedContent`) over `PhotoCaptureModel`, the half Android keeps in `PhotoCaptureScreen`'s state and effects, which takes the camera through `CaptureCamera` (`CameraLens`, `CameraBinding`, `CapturedFrame`, `PhotoCaptureResult`, `RecorderEvent`), the microphone through NyxDesignSystem's `MicrophonePermission`, and hands its captures to `PhotoCaptureActions` (`onCaptured`, `newVideoTarget`, `onVideoRecorded`, `onVideoDiscarded`, `onClose`); `AVCaptureCamera`, the AVFoundation `CaptureCamera`; the previews as `#Preview`s (`PhotoCaptureScreenPreview.swift`), with right-to-left and large-text variants | Done; the composition root builds the screen in the chat's camera slot (`ChatScreenSlots`, `ChatCamera`), over an `AVCaptureCamera` for each opening, the app's microphone permission, Settings through it and the app lock, with the actions over `ChatViewModel`'s camera members (see Composition root, Camera and viewer) | VideoRecordingControllerTest, MicrophoneAccessTest, PhotoCaptureControlsTest | VideoRecordingControllerTests, MicrophoneAccessTests, PhotoCaptureControlsTests, and iOS-only PhotoCaptureModelTests and AVCaptureCameraTests |
| Attachment viewer (F4, F7) | `attachmentviewer/AttachmentViewerViewModel.kt` (`AttachmentViewerUiState`), `AttachmentViewerScreen.kt` (`AttachmentViewerContent`, `viewerTitle`, `ViewerHeader`, `ImageViewer`, `VideoViewer`, `SecureVideoSurface`, `PendingContent`, `StatusMessage`) | In FeatureAttachmentViewer: `AttachmentViewerViewModel` (`AttachmentViewerUiState`, `AttachmentViewerEvent` for the navigation handler's `navigateUp`), over the chat's use cases and NyxDesignSystem's `AttachmentPlaybackController` and `AttachmentExportController`; `AttachmentViewerScreen` (`AttachmentViewerContent`, `viewerTitle`, `ViewerHeader` with `ViewerHeaderModel`, `ViewerPager` and its pages (`ViewerPage`, `VideoPoster`), `ImageViewer`, `ZoomableImage` with `ImageZoom`, `VideoViewer`, `VideoSurface`, `PendingContent`, `StatusMessage`, `ViewerBody`, `playbackTime`), which draws the image through `AttachmentImage` and hosts the export through `AttachmentExportHost` | Done; the composition root builds the view model for the viewer's back stack entry, which the chat's tile tap pushes, hands the screen the app lock and its events, and clears the view model when the entry leaves (see Composition root, Camera and viewer) | AttachmentViewerViewModelTest | AttachmentViewerViewModelTests (the paging cases among them), and iOS-only AttachmentViewerContentTests |
| Group member picker (F5) | `groupmembers/GroupMembersViewModel.kt`, `GroupMembersUiState.kt` (`MemberCandidate`), `GroupMembersScreen.kt` (`GroupMembersContent`, `PickerHeader`, `MemberSearchField`, `CandidateList`, the loading, failed, empty and no-match states, `InviteFooter`), `components/SelectableMemberRow.kt` (`SelectionIndicator`) | `GroupMembersViewModel` (`GroupMembersEvent`, `GroupMembersSavedState`), `GroupMembersUiState` (`MemberCandidate`), `GroupMembersScreen` (`GroupMembersContent`, `GroupMembersRenderPath`, `GroupMembersFooterText`), `SelectableMemberRow` (`SelectableMemberRowModel`, `SelectionIndicator`), in FeatureGroups; `GetConversationsUseCase` is taken as `any NoParamsUseCase` | Done; the navigation to it from the group creation modal and the chat header is NyxAppCore's (see Composition root) | GroupMembersViewModelTest, SelectableMemberRowUiTest | GroupMembersViewModelTests, SelectableMemberRowUiTests |

The view model tests are Android's under their names, with use cases stubbed by NyxTestSupport's
`StubUseCase` and `StubNoParamsUseCase` where Android mocks them, an error handler that records
where Android mocks `ErrorHandler`, and `advanceUntilIdle` waiting for the view model's jobs where
Android runs a `StandardTestDispatcher`; the pauses of `PinSetupViewModel` and `ChangePinViewModel`
run on a `TestClock`. `WelcomeViewModelTest` is `@Ignore`d on Android, as Mockito could not stub the
use cases before the view model's `init` ran; here they are stubbed first, so its cases run, and two
expectations follow the view model rather than the ignored test: a picked language comes back
marked as selected, and the language button opens the modal even when the languages failed to
load. `ChangePinViewModelTest`'s shake check reads the state once the rejection shows, before the
pause that resets the entry, where Android collects every state the flow emits and looks for a
shake among them, as an `@Observable` state has no stream of its past values.
`TermsAndConditionsViewModelTest`'s session start is recorded by a
`SetupCompletionHandling` of the test's own where Android mocks `AuthenticationStateManager`. The
ports add tests of the cancellation branches (see Platform differences), of the PIN digits kept out
of a state's description, of the half-second wait before the PIN is saved, and of the rules
Android keeps in its composables: the biometrics screen's prompt and settings modal, the display name's limit, the
line under the PIN dots, the carousel's loop and the language search.

The Settings tests are every case of `SettingsViewModelTest` under its name, over
`SettingsFixture`, whose stubs answer as Android's `setUp` stubs its mocks; the lock timeout read is a
`StubNoParamsSyncUseCase`, as the use case is synchronous on iOS. Where Android collects the
events and cancels the collector, a test lets the view model go, which ends its events, so it
sees every event sent (`SettingsEventLog`). `should restore an in-flight rename from
SavedStateHandle after process death` restores from a `SettingsSavedState` the test fills (see
Platform differences, Settings saved state). The ports add tests of the load at the first
appearance and of a retry, of the spinner a read that throws leaves up, as on Android, of the
state a tap changes before its job runs, of the rename kept in the saved state, of the biometric
prompt guard (a second tap while a prompt is pending raises none, a tap after its outcome or a
resume asks again; see Platform differences, Settings biometric prompt), of accepting the
enrolment prompt, which `SettingsViewModelTest` has no case of either, of a failed
turn-on of background delivery, of the settings notice a tap clears and of a failed language
write; of the render paths, the rows and texts of each section, the version text, the lock
timeout rows, the switch's geometry and colours and the line box Compose gives text; of when the
tab resumes; and of what the screen does with each event: the prompt and its outcomes, the
enrolment settings, the rename's announcement and the settings pages a notification row tries.
The four Settings cases of `BackgroundDeliverySettingUseCasesTest` are
`BackgroundDeliverySettingUseCasesTests`, with a case of the notification access read.

The Chats tests are every case of `ChatsViewModelTest` and `ChatListPreviewTest` under its name,
over `ChatsFixture`, whose stubs answer as `setupSuccessfulMocks` stubs Android's mocks. Android
mocks `FilterConversationsUseCase` and stubs each call with what the real one returns; here the
real one filters, so each case's expectation holds of the real rule, and the stubs answer every
call where an unstubbed Mockito call answers an empty list or null. Android's
`advanceTimeBy(300L)` is `TestClock.advance(by:)` after `runCurrent`, which lets the debounce go
to sleep first. Where Android verifies its `NavigationHandler` and `GlobalModalManager`, a test
reads the events, letting the view model go so the log ends (`ChatsEventLog`); `onConversationClicked
navigates correctly` and `onStartNewChat is handled without errors`, which assert nothing of the
navigation or the chooser on Android, check the event and the chooser here. The ports add tests
(`ChatsViewModelPortTests`) of the start at the first appearance, of the filtering that waits for
the first settled query, as `combine` does, of the debounce and its restart, of a search that
restarts on a new query (see Platform differences, Chats search), of the message search by
filter, of the events and the sheets, of the menu's actions it does not draw and of a blank id, of
the refresh that replaces the collectors, of the guard that ignores a second tap on a contact
while its lookup runs (see Platform differences, Chats contact tap), and of each job's failure
and cancellation; of the
content path, the rows' lookups, the derived flags, the text styles and the event router
(`ChatsScreenModelTests`); and of the components' models in NyxDesignSystem (see Components).
`ChatListPreviewTests` adds a case of the ids compared by their code units. No Android case is
left out.
The whistle tests are every case of `WhistlesViewModelTest`, `StartWhistleViewModelTest`,
`OrgDirectoryViewModelTest`, `OrgDetailViewModelTest` and `OrgVerificationTest` under its name.
The tab's use cases are a `StubNoParamsUseCase` and the real delete and mute use cases over
`FakeMessageRepository`; the directory screens' use cases run for real over
`FakeOrgDirectoryRepository` and `FakeWhistleRepository`, whose calls stand for Android's verified
mocks, and the directory is a `DirectoryFeed`, the test's port of the `MutableStateFlow` Android's
tests set, which `settle` waits on beside the view model's jobs where Android runs
`advanceUntilIdle`; the 300 ms pauses run on a `TestClock`. Where Android verifies the navigation
handler, a test reads the view model's events, and lets the view model go where it checks that
none was sent. `should not read the user profile`, which reads the constructor's parameter types
on Android, reads every stored property of the view model and its base; `should keep the draft
out of saved state`, which reads the `SavedStateHandle`'s keys, checks that the draft is held by
the view model's state alone, as it takes no saved state (see Platform differences, Whistle
drafts). The ports add tests of the first appearance, of the pause of each search, of the tab's
menu, mute and delete confirmation, of a second Send while one runs, of a blank organisation id,
of a failed retry, of the links dropped before they are drawn, of the stricter dates `java.time`
refuses, of the render paths, the banner, the rows, the chips, the texts of the form and the
detail, of the links that may open, and of the shared whistle components.

The lock tests run the real `AuthenticationStateManager` over the NyxTestSupport fakes
(`SessionFixture`), as `LogInViewModelTest` and `AppLockDeadlineTest` run Android's over mocks of
its collaborators. `AppLockDeadlineTest`'s scheduler is a `TestClock`, which the deadline timer
waits on, and its `elapsedRealtime` the boot reading plus the test clock's time plus the time a
test stalls, as a suspended process or a deep sleep does; `AppLockObserverTest`'s mocks of the
session and the policy are recording fakes. `AppViewModelTest`'s cases run over the real use cases
and `FakeDeviceIntegrityRepository`, whose policy answer each test sets. The ports add tests of the
login screen's user data, PIN messages, lockout countdown and state description, of the biometric
prompt and the greeting, of the warning's texts and width, of when the cover shows, of a timeout
that cannot be read, of the wall time kept beside the trip to the background, and of the lifecycle
the observer follows; and of what iOS adds: a lockout end or attempts read that fails and is
retried on the next tick, the lockout modal's guards (`LoginModal`) and the biometric calls it
refuses, the one-shot `loginSuccess` (`LoginSuccessHandoff`, `onScreenAppeared()`), the store of
the wall time across a relaunch (`AppLockBackgroundStore`), the cover's unknown start, the
warning's tap-outside bounds and the inline error colour.

The contact tests are the cases of `NewContactViewModelTest`, `QrGenerateViewModelTest` and
`QrScanViewModelTest` under their names, over fixtures whose stubs answer as Android's mocks
(`NewContactFixture`, `QrGenerateFixture`, `QrScanFixture`); the scan flow runs the real AUTH,
INVITE, DID and conversation use cases over NyxTestSupport's fakes where Android mocks the use
cases, and the QR messages go to a `RecordingQrErrorProvider`. The view models start on
`onAppear()` where Android's start in `init`, and the mediator connection's observer never ends,
so a test waits until the observer is back for its next value and every other job is done, where
Android's run on an `UnconfinedTestDispatcher`. Android ignores five cases of
`QrGenerateViewModelTest`, as the generation its `init` starts does not run on its test
dispatcher; they run here, and `formatDidForDisplay formats long DIDs correctly` expects
`did:peer:1234567890a...34567890`, the last eight code units the formatter keeps, where the ignored
test expects seven. Android ignores four cases of `QrScanViewModelTest`, which expect a granted
permission to start the repository's scan and its stream to hand in the code; `invalid QR code
scanned shows error` runs here, the code handed to `onQrCodeScanned` as the camera hands it, and
the other three are not ported (below). Start's navigation, which Android leaves unverified, is
checked through `NewContactEvent.openChat`. The log line of `no INVITE is sent when the PENDING
conversation cannot be created` is read through `BaseViewModel.testLogSink`, the task-local sink a
feature module's tests bind around the making of a view model, as Android's read `ShadowLog`; the
line has no emoji and no error attached, where Android's has the one and is checked for the
other. The ports add tests of the first appearance, of the state set before a job runs, of the
banner of a failed load, toggle or start and the quiet end of a cancelled one, of the connection
the generation waits for, of the no-connection, unexpected-error and cancelled generations, of the
camera checks, the permission prompt and its answer, the cooldown, a payload without a nonce, a
failed validation and AUTH, a cancelled DID generation, AUTH, profile read and INVITE (whose PENDING row stays,
as on Android), the same and a different code re-scanned during a slow AUTH, the pause and resume, the scan flow's logs, which carry no DID, nonce, name or id,
and the derived sections; of the invite modal request held under the lock
(`QrScanSectionTests`); of when the camera runs and where its codes go, over a fake camera
(`QrCameraControllerTests`); and of the invitation modals' controls, the unnamed group, the tab
names and the inline colours (`InvitationModalTests`).

Not ported for the contacts: three `@Ignore`d cases of `QrScanViewModelTest`, `camera permission
granted starts scanning automatically`, `permission request success starts scanning` and `valid QR
code scanned updates state correctly`, as the first two expect a granted permission to call
`startQrScanningUseCase` and the third also `isValidCode` set, which neither view model does
(`QrScanViewModelTests` pins what they do: a granted permission marks scanning, and a valid code
stops it and asks for the invite modal); and the screens' part of `GlobalModalManager`
(`showQrScanInviteModal` and the modal states the scan tab follows) with its host in
`Navigation.kt` and `GlobalModalManagerTest`, which move with the app shell.
The chat tests are every case of `ChatViewModelTest` under its name, over
`Navigation.kt` and `GlobalModalManagerTest`, which are NyxAppCore's (see Composition root).
The chat tests are every case of `ChatViewModelTest` under its name but five, over
`ChatFixture`, whose stubs answer as Android's `setup` stubs its mocks: the use cases the view
model takes as protocols are `StubUseCase`s, and the rest run for real over NyxTestSupport's fakes
(`FakeMessageRepository`, `FakeGroupRepository`, `FakeWhistleRepository`,
`FakeWhistleAttachmentsRepository`,
and the camera's `FakeCapturedPhotoRepository` and `FakeCameraVideoRepository`, new with this
port). Every stub stream ends after its values, as `flowOf` completes, so `advanceUntilIdle` sees
the view model settle; where Android feeds a `MutableStateFlow` or a `MutableSharedFlow` (the
conversation row that arrives late, the groups the creator removed us from, the attachment send
failures), the test keeps a stream open, feeds it and waits on the state it changes. Where Android
re-stubs a flow after its shared view model drained one, the port stubs before it builds. A
verified navigation is an event in a `StreamLog`; one Android verifies `never()`, and an empty
toast list, is a log that ended empty when the test let the view model go. That a closed whistle
never shows its composer, which Android reads through `uiState.map { }.toList()`, is read through
Observation (`ObservedValues`). The export menu and voice note cases run the real
`ExportAttachmentUseCase`, `OpenAttachmentPlayerUseCase` and `CloseAttachmentPlayerUseCase` over
`FakeAttachmentExportRepository` and `FakeAttachmentPlaybackRepository` (new with this port), and
drive each player the view model opens through a `FakeAttachmentMediaPlayer`, where Android mocks
the use cases and Media3's `Player`. The port adds
cases of a pick marking its picks as being read in the call, before its job starts, as
`Dispatchers.Main.immediate` runs the job up to there, and of a blank pick marking nothing.
`ChatRowsTest`'s media cases check the tiles a bubble draws: what each offers
(`AttachmentAction.DOWNLOAD`, `EXPORT` and `CANCEL` in `items[].actions`) and `canCancel`.
`WhistleConfirmationTest` and `ChatUiStateTest` are ported whole.

`ChatViewModelAttachmentsTest`, `ChatViewModelVoiceNotesTest` and
`ChatViewModelWhistleAttachmentsTest` are every case under its name, over the same fixture and
`ChatAttachmentFixtures.swift`, with iOS-only cases of the public handlers Android's suite leaves
out (the sheet's and the hint's dismissal, the camera closing). Android's `MutableStateFlow`s of the peers' features, the thread's
record and the recorder's state are a `SupportFeed` or a `StateValue` in the cases that push a newer
value, and a stream that ends after its value elsewhere. A stream left open is a job that never
ends, so those cases settle on the jobs other than it (`settle(_:open:)`) and wait for the state a
pushed value makes. A `CompletableDeferred` a stub suspends on is a `TestGate`, `inOrder` is a
`Timeline`, "Hold to record" runs on a `TestClock`, and a captor is the stub's recorded calls. A
captured frame's bytes are checked through a keeper that answers only for them, as
`FakeCapturedPhotoRepository` records a frame by its size. Where Android destructures the selection
after two picks it lets run together, the port settles between them or finds each item by its
origin, since two jobs on the main actor may end in either order.

`AttachmentUiTest`, `AttachmentPlaybackControllerTest`, `AttachmentExportControllerTest` and
`MicrophoneRefusalTest` are every case under its name but one, over a `BaseViewModel` as the scope,
a `TestClock` and the fakes above; `MicrophoneRefusalTests` adds iOS-only cases of `MicrophoneGate`.
`AttachmentExportHostTest` composes the host over an `ActivityResultRegistry`; the port drives
`AttachmentExportHostDriver`, the host's lifecycle without its view, over a launcher that records
what it starts. The component tests (`AttachButtonTest`, `AttachSheetTest`, `AttachmentExportUiTest`,
`ExportConfirmationLinesTest`, `VoiceRecordButtonTest`, `WhistleAttachmentUiTest`) drive composables
through their semantics tree or dispatch `MotionEvent`s; the ports read the models and rules the
views draw from (`AttachButton`'s label, value and `tap()`, `AttachSheetContent.entries`,
`SelectionStripModel`, `VoiceHoldGesture` at the composer's cancel distance, `VoiceRecordButton`'s
VoiceOver toggle, `VoiceRecordingIndicator.timeText`, `ExportMenuEntry`, `exportConfirmationLines`,
`AttachmentTileModel`'s gestures and controls, `WhistleWarningSheetModel`, and
`WhistleConfirmArming` on a `TestClock`), with the texts compared to the catalog's. Which closure a
button calls is the views' wiring. Not ported: `AttachmentExportHostTest`'s `the document picker is
asked for the save's type and suggested name, and returns only a created document`, which checks
Android's `SaveDocumentContract`; `MicrophoneRefusalTest`'s `should open Nyx's details screen in the
settings`, which checks Android's `openAppDetailsSettings` intent; both are the composition root's
on iOS (`AttachmentExportLauncher`, `MicrophonePermission.openSettings()`). And
`VoiceRecordButtonTest`'s `should keep the mic out of the system's edge gestures`, as iOS keeps its
back swipe on the leading edge, away from the mic (Platform differences, Chat microphone).

The voice note's speed and seek, the album and the viewer's pages (`303b308`, `536ac89`, `3a23430`,
`19a7201`, `af64b8b`, `251b729`): `AttachmentPlaybackControllerTest`, `PlaybackSpeedRepositoryImplTest`,
`DraftPlaybackTest`, the voice cases of `ChatViewModelVoiceNotesTest` and the paging cases of
`AttachmentViewerViewModelTest` run over the same fakes, each under its name, with the iOS-only
cases named under Platform differences. `PlaybackSpeedRepositoryImplTest`'s three cases are
in `PlaybackSpeedRepositoryImplTests` under their names, with a stored-as-text case and a use-case
case of its own. `DraftPlaybackTest` is `DraftPlaybackTests` over
the real `VoiceDrafts`, `AttachmentViewStore` and `BlobDataSource`; its zeroing case is replaced
(see Platform differences, Key copy of a draft). The Compose UI tests have no direct iOS form
and are read from the models the views draw from: `VoiceBubbleUiTest` and
`PendingVoiceNotePlayerUiTest` from `VoiceTileModel`, `SpeedChipModel` and
`PendingVoiceNotePlayerModel` (the time, the chip's label and description, whether the track is a
slider, what a paused note says, the remove and play labels), with `SeekTrackGestureTests` on the
track's touch rules and `VoiceBubbleLayoutTests` and `PendingVoiceNotePlayerLayoutTests` laying
the real views out at 375 by 667 and at `.accessibility5`; `AttachmentAlbumUiTest` from
`AlbumModel`, `AlbumDotsModel` and `AttachmentTileModel`, with `AlbumGridLayoutTests` laying the
real `AlbumGrid` out around cells that report their frames, and `PictureFrameLayoutTests` the
square frame; `ChatHazeSourcesTest` as `ChatHazeSourcesTests` over the flag the chat blurs by.
Not ported: the taps of `VoiceBubbleUiTest` and `PendingVoiceNotePlayerUiTest` (`should ask for
the next speed when the chip is tapped`, `should ask to play when Play is tapped`, `should remove
the note from its own button`), which click a Compose node: the closure the view calls is wiring,
and what the closures do is `ChatViewModelVoiceNotesTests` (`onVoiceDraftPlay`,
`onVoiceSpeedCycle`, `onVoiceSeek`, `onRemoveVoiceNote`); the chip and the buttons they land on
are named by the model cases, under changed names. `AttachmentAlbumUiTest`'s cases keep their
names but its clicks and long presses are read, not made (`a cell opens the viewer on its own
item...`, `a download in a cell keeps its ring with Cancel...`, `a remote cell offers Download and
a long press exports...`): each tile is built for its own item, so its tap and long press are that
item's own, which `AttachmentTileModel` decides; and the pager's second and third pages are read
from `AlbumModel.pages` and `AlbumModel.frames`, because the lazy pager lays them out only as they
scroll in. `SetProgress` of Android's slider has no iOS twin (see Platform differences, Voice
note seek).

`LeaveGroupUiTest`, `RemoveGroupMemberUiTest` and `SelectableMemberRowUiTest` drive composables
through their semantics tree; the ports read the models and rules the views draw from
(`GroupConfirmationTexts`, `ChatStatusBannerContent`, `GroupMemberRowModel`,
`OwnMessageRow.showsRetry`, `DeleteConfirmationType(conversationType:status:)`,
`SelectableMemberRowModel`), with the
texts compared to the catalog's. They cannot check a tap on Cancel, Leave, Remove, a row's remove
action or a picker row reaching its closure, nor the confirmation announced by its question
(`PaneTitle`), which are the views' wiring; `should list the members of a group we left without
offering to add any` checks the rule the screen applies (a group we left passes no "Add members")
rather than the sheet's missing row. `LeaveGroupUiTest`'s `should offer Leave group when the
screen gives it, above Delete, and call it` and `should leave Leave group out when the screen does
not give it` drive the design system's `MenuItemsList`, so they run under their names in
NyxDesignSystemTests' `ComponentModelTests`, over `ChatMenuModal`'s entries (`entries`, `select`);
`LeaveGroupUiTests` adds the rule by which the screen gives the menu the entry, for an ACTIVE group
only (`chatMenuLeaveGroup`). Not ported here: `LeaveGroupUiTest`'s `should mark a group we left in
the chat list, and an active one not at all` and `RemoveGroupMemberUiTest`'s `should mark a group
whose creator removed us Removed in the chat list, and one we left Left`, which are the chat list's
row (S12.4).

The member picker tests are every case of `GroupMembersViewModelTest` under its name. Android's
`NavigationHandler` mock is the picker's events (`GroupMembersEventLog`); its `SavedStateHandle`
holding a restored selection is a `GroupMembersSavedState`; the hot source of `should replace the
previous collection rather than stack one when retried` is a `HotConversations` that counts its
subscribers, as `MutableStateFlow.subscriptionCount` does. `should mark a member the creator
removed as not pickable` also presses Invite after the inert tap, so "nothing is sent to him" is
checked against a send that was asked for.

Chat attachments. The chat's attachment half is ported member by member. What the attachment
viewer (S12.8) shares is in NyxDesignSystem's `Attachments`, since a feature module sees no other:
the tiles' mapping (`AttachmentUi`, `toAttachmentUi`), `AttachmentDefaults`, `formatPlaybackTime`,
the player (`AttachmentPlaybackController`) and the export menu with its host
(`AttachmentExportController`, `AttachmentExportHost`). NyxDesignSystem takes NyxFoundation and
NyxProtocol for them, for the log and the attachment kinds. `MediaSummary` stays in FeatureChat
beside the chat's send failure it carries. The view model builds its player and its export over
`ExportAttachmentUseCase`, `OpenAttachmentPlayerUseCase` and `CloseAttachmentPlayerUseCase`, and
drives each `AVPlayer` it opens through an `AttachmentMediaPlayer` (`makeMediaPlayer`,
`AVAttachmentMediaPlayer` unless a test hands it a fake). The screen draws the tiles, the cancel
control under a sending attachment message, the attach control and its hint, the selection strip,
the voice recording indicator and button with the microphone's reason, the attach sheet and its
pickers, the whistle attachment warnings and the export host itself; `ChatScreenSlots` keeps the
status banner, the close-whistle confirmation (S12.9's `WhistleBanner` and
`CloseWhistleConfirmationModal`) and the camera (FeatureCamera), each nil until the composition
root supplies it; it supplies all three (see Composition root, Camera and viewer). Left nil, as in
previews, the banner's message is a plain line and the confirmation and the camera are left out. The pickers
and the microphone come in through ports (`AttachmentPicking`, `MicrophonePermission`), and the
export launches and the pictures through the environment (`attachmentExportLauncher`,
`attachmentImageLoader`); the composition root supplies all four. A file card's meta line joins the size and the type with "·", a literal outside the string
catalog as Android's `META_SEPARATOR` is. The conversation's menu and
its delete confirmation take the chat list's builders, S12.4's `ChatItemModel(conversation:)` and
`DeleteConfirmationType(conversationType:status:)`. `ChatGlyph` draws the header, status, member,
send, composer and tile glyphs as SF Symbols where `MaterialIcon` has none; `MaterialIcon` gains
the attach sheet's and the export menu's (`photoCamera`, `photoLibrary`, `attachFile`, `share`,
`save`).

Camera and viewer. `VideoRecordingControllerTest`, `MicrophoneAccessTest`,
`PhotoCaptureControlsTest` and `AttachmentViewerViewModelTest` are every case under its name. The
controller's and the microphone's are plain state machines, as on Android. `PhotoCaptureControlsTest`
composes the controls under Robolectric; the port reads what `PhotoCaptureControls` draws and
which closure a tap raises (`tapMode`, `tapRecord`, `tapShutter`), as the other component tests
do. `MicrophoneAccessTest`'s `should hide the line once the microphone is granted outside the app
and the screen resumes` drives a Robolectric lifecycle on Android; the port drives
`PhotoCaptureModel.onSceneActive()` over a fake permission (`CameraFixture`), which is where iOS
reads the grant again. The configuration-change cases of `VideoRecordingControllerTest` run on
the controller, as on Android; nothing on iOS calls `onConfigurationChange()` (see Platform
differences, Camera lifecycle). The viewer's cases run over `AttachmentViewerFixture`, with the
messages in a `SupportFeed`, the player through `FakeAttachmentPlaybackRepository` and
`FakeAttachmentMediaPlayer`, and the playback's progress on a `TestClock`. The ports add tests of
the camera's screen model over a fake `CaptureCamera` (the permission and its refusal, the
bind and a stale one, a photo and a photo after leaving, the microphone asked once, a recording's
start, end and failure, the target that cannot be made, the leave, the return and the lock
(`PhotoCaptureModelTests`)), of the AVFoundation adapter's pure parts, of what it answers
before it is bound and on a simulator without a camera, and of its session's microphone, over a
stand-in input, never in for a recording the movie output cannot take and out once a recording
ends, whole or not (`AVCaptureCameraTests`), of the viewer's
single start, its logged failure and its unopenable video, and of the viewer's title, body,
export menu, playback time and zoom (`AttachmentViewerContentTests`). No Android case is left
out. The shared pieces moved to where both features see them: the microphone port, the toast,
the live regions and `isOwnMessage(senderId:currentUserDid:)` to NyxDesignSystem, Kotlin's
`combine` of two flows to NyxDomain's `collectCombined(_:_:_:)`, which the chat and the viewer
take, and the tests' `SupportFeed`, `StreamLog` and `FakeMicrophonePermission` to NyxTestSupport.
`collectCombined` ends at the first error of either stream, as `combine` does, where the chat's
own copy waited for the other stream to end first (`CollectCombinedTests`).
`MaterialIcon` gains the camera's and the viewer's glyphs (`moreVert`, `playArrow`, `pause`,
`download`, `cameraswitch`), and `AttachmentImage` takes a content mode, `.fit` for the viewer.

Not ported here: `ErrorMessageConverterTest` but its three `toAppError` tests, which moves with
`toBannerMessage` and the banner host; the onboarding steps of `androidTest`'s
`NavigationTest` (`welcome_screen_navigates_to_pin_setup`, `back_navigation_works_correctly`),
which move with the navigation; the onboarding view models' rows of
Ported with the composition root (see Composition root): `ErrorMessageConverterTest` but its
three `toAppError` tests, as `ErrorMessageConverterTests`, beside `toBannerMessage` and the banner
host; the onboarding steps of `androidTest`'s `NavigationTest`
(`welcome_screen_navigates_to_pin_setup`, `back_navigation_works_correctly`), in
`NavigationTests`; and the lock's part of the app shell, `AppViewModel`'s network status and
version update, `ProcessDeathRestore` and `MainActivityRestoreWiring`. Not ported here: the
onboarding view models' rows of
`architecture/PrePinInjectionGraphTest`, which checks Hilt's graph and has no counterpart where
the composition root builds each view model by hand; two of `AppLockDeadlineTest`'s cases,
`should lock at the deadline but close only when an engaged call ends` and `should not report the
session closing to the socket while an engaged call defers the close`, as the app has no calls
and nothing defers the close (see Platform differences); and `LaunchIntentsTest` and
`ProcessInstanceStateTest`, whose classes have no counterpart (see Composition root).

## Protocol

The DIDComm message bodies, in `NyxProtocol` (NyxCore, `Sources/NyxProtocol/Bodies`). A codec
builds a body as a `JSONObject` and reads one from a `JSONValue`, the values of the one org.json
port the transport frames use too (`Sources/NyxProtocol/JSON`, the JSON row of Transport), as
nyx-android reads and writes both with its one org.json; handing the text to Navia and
the lookups around a message are the transport's and the repositories'. nyx-android paths are
under `app/src/main/java/com/nyx/nyxchat`. The `body_*.json` fixtures in
`Packages/NyxCore/Tests/Fixtures` are the bodies of the Android tests named in `PROVENANCE.md`,
and `BodyFixtureProvenanceTests` checks each against its row. "Android tests" names the test
classes whose body-level cases are ported, under their test names; their other cases test
lookups and storage and are not ported here.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| JSON values, parser and writer | `org.json` (`JSONObject`, `JSONArray`, `optString`, `isBlank`, `take`); Navia's serde_json text of a body | the org.json port (Transport's JSON row), with `JSONValue.parseStrict` and `compactText` for the text that crosses the Navia FFI, and `AndroidText` | Done | | JSONValueTests, AndroidTextTests |
| Body size | `data/attachments/CompactJsonSize.kt` | `CompactJsonSize` | Done | | CompactJsonSizeTests |
| Message types | the `TYPE_*` constants of `InviteRepositoryImpl`, `GroupRepositoryImpl`, `WhistleRepositoryImpl`, `MessageRepositoryImpl` and the `Incoming*Handler`s | `DIDCommType` | Done | | `namesTheTypes` in InviteBodyTests, WhistleBodiesTests and FetchStatusBodyTests |
| `invite`, `invite-accept` | built in `data/repository/InviteRepositoryImpl.kt`; read in `domain/invite/usecase/ProcessIncomingInvitationUseCase.kt` and `ProcessInviteAcceptUseCase.kt` | `InviteBody` | Done | ProcessIncomingInvitationUseCaseTest | InviteBodyTests |
| `group-invite`, `group-invite-accept`, `group-members`, `group-leave`, `group-remove` | built in `data/repository/GroupRepositoryImpl.kt`; read in `domain/group/handler/IncomingGroupMessageHandler.kt` | `GroupInviteBody`, `GroupInviteAcceptBody`, `GroupMembersBody` (`GroupRosterEntry`), `GroupLeaveBody`, `GroupRemoveBody` | Done | IncomingGroupMessageHandlerTest, GroupRepositoryImplDuplicateInviteTest, GroupRepositoryImplOwnLeaveTest | GroupBodiesTests |
| Whistle `open`, `accept`, `close` (protocol 2.0) | `data/repository/WhistleRepositoryImpl.kt`, `domain/whistle/model/WhistleCloseReason.kt` | `WhistleOpenBody` (protocol `2.0`, no text), `WhistleAcceptBody` (`threadDid`), `WhistleCloseBody` (`orgId`, `threadDid`, for a close from the opener DID), `WhistleCloseReason`; `DIDCommType`'s `whistleOpen` and `whistleAccept` are `navia-whistle/2.0/…`, `whistleClose` stays `1.0` | Done | WhistleRepositoryImplTest | WhistleBodiesTests |
| Whistle `thread-rebind` (`navia-whistle/2.0`, nyx-android's whistles protocol), source side | `data/repository/WhistleRepositoryImpl.kt` (`handleWhistleRebind`), `data/ratchet/RatchetService.kt` (`rebindPeer`), `data/local/dao/MessageDao` (`reassignWireSender`), `IncomingWhistleMessageHandler` | `WhistleRebindBody` (`threadDid`, `bundle`), `DIDCommType.whistleThreadRebind` (inner message of the ratchet session only, never in `RatchetWire.bareTypes`), `WhistleRepositoryImpl.handleWhistleRebind`, `RatchetService.rebindPeer` (and `RatchetSealer`, `NaviaManager.rebindRatchetPeer`, `NaviaRepository.rebindRatchetPeer`), `MessageStore.reassignWireSender`, `IncomingWhistleMessageHandler` (routes it, replays held `delivered` receipts under the new DID, no notification) | Done: unit-tested, no transport until T16 | WhistleRepositoryImplTest | readsTheRebindVector in WhistleBodiesTests, `threadRebindIsNeverBare` in RatchetWireTests, RatchetServiceTests (`rebindMovesThePair`, `rebindStartsANewLineage`, `rebindTwiceKeepsTheSession`, `rebindIsAtomic`, `rebindRunsAlongside`, `rebindAlongsideFailureUndoesTheMove`, `rebindAnnouncesOnce`), MessageStoreWireIdentityTests (`reassignWireSenderMovesBothColumns`), NaviaManagerRatchetTests (`rebindReachesTheRatchet`, `rebindRunsTheAlongsideWithTheMove`), NaviaRepositoryImplTests (`rebindFailures`, `rebindAlongsideFailure`), IncomingWhistleMessageHandlerTests (`routesRebind`, `replaysAfterTheRebind`, `rebindNotifiesNobody`), WhistleRepositoryImplTests (`rebindMovesPairMessagesThenParticipant`, `rebindReplayAfterApplyIsANoOp`, `rebindReplayAfterAFailureCompletes`, `rebindFailureKeepsTheOldPair`, `rebindServesAfterTheThreadMoved`, `rebindMovesQuotes`, `rebindFailureKeepsTheQuotes`, `rebindForgetsTheOldDidForGood`, `rebindRoundTrip`, `rebindOpenerCloses`), MessageRepositoryImplWhistleTests (`flushAfterARebind`) |
| Ratchet wire (`navia-ratchet/1.0`) | `data/ratchet/RatchetWire.kt`, `domain/model/InboundChannel.kt`, `data/ratchet/PeerBundle` (the `rk` of a QR code, invite and accept) | `RatchetWire` (the outer `{v, ct}` body with padding, the inner `{id, type, body, created_time, sent_at?}`, the bare type sets, `init`, `hello`), `PeerBundle` (`ik`, `otk`, 32 bytes each, the one-time ML-KEM-768 key `kem`, 1184 bytes, all unpadded URL-safe base64, and `caps`, a JSON integer 0 to 255; no bundle without `kem`), `InviteKeys` (what a QR code or link carries: `{ik, otk, caps, kh}`, `kh` the SHA-256 of `kem`, read from the strictly parsed text so `caps` as `0x10` or `010` is refused; the key itself is fetched with `prekey-get` through `PrekeyExchange` and `MediatorInviteKeys` and checked by `InviteKeys.bundle(with:)` before any INVITE or session), `InboundChannel` | Done. `sent_at` is the time a message was written, named inside the sealed inner message by a resend of history only (`NaviaManager.sentAt(of:)` takes it from the plaintext envelope, an integer only, and hands it to the sealer; it never rides outside the ciphertext). The receiver (`InboundReceivedAt.timestampOf`) stores the message at that time, held to at most the mediator's time and at least the resend window (`AppConstants.Ratchet.resendMaxAge`) before it; a value that is no time is ignored | RatchetServiceTest (the wire cases), InboundReceivedAtTest, RatchetSealerTest, NaviaManagerTest | RatchetWireTests, RatchetServiceTests, InboundReceivedAtTests, InboundMessageJsonTests, RatchetSealerTests, NaviaManagerRatchetTests, WebSocketManagerInboundPipelineTests |
| `did:peer:2` syntax check | `utils/PeerDid.kt` (`PeerDid.isWellFormed`, `MAX_CHARS`) | `PeerDID` (`isWellFormed`, `maxCharacters`), a scan over the UTF-8 bytes, not a regular expression (see Platform differences, Whistle thread DID) | Done | PeerDidTest (but `accepts the real FIXED_MEDIATOR_DID`; see Test audit, Not ported in the whistle 2.0 port) | PeerDIDTests |
| Reply (`reply_to`) | `domain/model/ReplyTo.kt` (`ReplyTo`, `ReplyKind`), `domain/model/ReplyToCodec.kt` (`encode`, `decode`, `bodyOf`, `splitBody`, `SplitBody`, `MAX_SNIPPET_CODE_POINTS`, `MAX_DID_BYTES`) | `ReplyTo`, `ReplyKind`, `ReplyToCodec` (`Sources/NyxProtocol/Bodies/Reply`), bit for bit: the body of a reply is the object `{"text", "reply_to": {"id", "from", "kind", "text"?}}` and a plain message stays a string; anything that is not a whole reply object reads as the text that arrived; a snippet is cut to 160 code points, a sender over 2048 bytes is no quote; a body that carries a `link_preview` is an object too, which `bodyOf(_:replyTo:linkPreview:)` writes and `splitBody(_:isWhistle:)` reads (a whistle thread drops it and keeps the text and the quote) | Done | ReplyToCodecTest | ReplyToCodecTests, ReplyToFixtureTests (reads `reply_to_fixture.json`, which `scripts/fixtures/transport/generate.sh` has Android's `ReplyToCodec` write: a reply to text, to an attachment, a long text, unicode, a missing field and malformed input), JsonTextTests |
| Link preview (`link_preview`, nyx-android's whistles protocol) | `domain/model/LinkPreview.kt`, `LinkPreviewCodec.kt` (`encode`, `decode`, `encodeStored`, `decodeStored`, `isPreviewableUrl`, the caps `MAX_TITLE_CODE_POINTS`, `MAX_DESCRIPTION_CODE_POINTS`, `MAX_THUMB_BYTES`); `java.util.Base64` | `LinkPreview` (`pageDescription` for Android's `description`, which `CustomStringConvertible` keeps a Swift type from naming; the wire key stays `description`), `LinkPreviewCodec`, `JavaBase64` (the JDK's basic decoder: the alphabet only, optional padding, the leftover bits ignored), in `NyxProtocol/Bodies/LinkPreview` and `NyxFoundation`, bit for bit: an https URL that is in the text, a title that is not blank, a thumbnail that is a baseline JPEG of at most 32 768 bytes, cuts by code points; `containsCodeUnits` compares by UTF-16 units as Kotlin's `contains` does | Done; Swift strings hold no lone surrogate, so a cut that splits a pair gives U+FFFD | LinkPreviewCodecTest | LinkPreviewCodecTests, LinkPreviewFixtureTests (reads `link_preview_fixture.json`, which `scripts/fixtures/transport/generate.sh` has Android's codec write; sha256 in `PROVENANCE.md`), JavaBase64Tests |
| `delivered` receipts | `domain/message/handler/IncomingDeliveredReceiptHandler.kt`, `MessageRepositoryImpl` (sending), `domain/model/MessageId.kt` (the message id rule) | `DeliveredBody`, `MessageIdRule` | Done | IncomingDeliveredReceiptHandlerTest | DeliveredBodyTests |
| `delivered` receipt batching | `data/receipts/DeliveredReceiptBatcher.kt` (in front of `MessageRepositoryImpl.sendDeliveredReceipt`), `domain/message/DeliveredReceiptQueue`, the callers `IncomingChatMessageHandler` and `IncomingAttachmentMessageHandler`, `DisconnectWebSocketUseCase`, `SocketHoldImpl`, `AppVisibility.stops` | `DeliveredReceiptQueue` (NyxDomain) and `DeliveredReceiptBatcher` (NyxData/Message): one app-level queue (`AppContainer.deliveredReceipts`), which the session's handlers, the disconnect use case and the socket hold share; it holds each (conversation, sender) pair 2 to 8 s at random, sends at most 64 ids to a frame, never merges two senders or two conversations, and is flushed when the app leaves the foreground (`AppVisibility.stops`, which `AppForegroundStarts` yields), before an intentional disconnect and by `SocketHoldImpl.holdDown()`, and emptied at the app lock (`AppLockCleanup`). A flush that hangs gives up after 3 s, and one waits for a send a hold's timer has in hand. On iOS `AppLockObserver` also flushes the queue (`receipts`) when the background time is up, about 30 s after every trip to the background, while the session is open and before the park or the lock that the end of the time runs, so a receipt held then is sent where the deadline's lock and the device lock's park still drop it. A whistle's receipt goes through the same queue, one frame per (conversation, sender), and its link has to be up when the frame is written: `WhistleLinks.onBackground` waits for the queue's flush (bounded at 3 s by the queue) before it stops the links, and skips stopping them when the app is on screen again by then (`isVisible()`); `MessageRepositoryImpl.sendDeliveredReceipt`'s whistle branch reads the result of `sendUnconfirmed`, which no longer wakes a link that is down. A frame written on a link restarts its idle close, as `lastActivity` does on Android, so `MAX_HOLD_MS` stays under `LINK_IDLE_CLOSE_MS` from the delivery's ACK. `URLSessionWebSocketTask.send` returns once it has queued the frame, so before the links stop `WhistleLink.awaitWrites()` waits up to 1 s for the sockets to take what was written (`WhistleSocket.written()`) | Done | DeliveredReceiptBatcherTest, WhistleLinksTest (its receipt cases, all but the ones with a flush that hangs or throws, whose bound is the queue's own: `DeliveredReceiptBatcherTests.boundedFlush`, and the two that run the real batcher under the links, whose order `flushWaitsForTheSendUnderWay` and `flushesAtEveryStop` hold), the receipt cases of IncomingChatMessageHandlerTest and IncomingAttachmentMessageHandlerTest, DisconnectWebSocketUseCaseTest, SocketHoldImplTest | DeliveredReceiptBatcherTests (`holdEndsBeforeTheLinkCloses`), WhistleLinksTests (`backgroundFlushesReceiptsFirst`, `quickReturnKeepsTheLinks`, `unconfirmedSendWakesNothing`, `writeRestartsIdleClose`, `backgroundWaitsForTheSocketToWrite`), MessageRepositoryImplReceiptTests (`dropWhenTheWhistleLinkIsDown`), AppLockObserverTests, IncomingChatMessageHandlerTests, IncomingAttachmentMessageHandlerTests, DisconnectWebSocketUseCaseTests, WebSocketManagerConnectionTests |
| `fetch-status` | `domain/attachment/handler/IncomingFetchStatusHandler.kt` | `FetchStatusBody`, `FetchStatus` | Done | IncomingFetchStatusHandlerTest | FetchStatusBodyTests, IncomingFetchStatusHandlerTests (the handler, under Domain) |
| Control frames (`chat-timer`, `reaction`, `message-edit`, `message-delete`, `contact-confirm`; nyx-android's whistles protocol) | `domain/control/ChatTimer.kt`, `ReactionFrame.kt` (with its emoji rules), `MessageEditFrame.kt`, `MessageDeleteCodec.kt`, `ContactConfirmCodec.kt`, `InviteVerificationCodec.kt`, `ContactFingerprint.kt`, `VerifyLinkCodec.kt`, `utils/Base64Url.kt`, the `TYPE_*` constants of the handlers | `DIDCommType` (`chatTimer`, `reaction`, `messageEdit`, `messageDelete`, `contactConfirm`), `ChatTimer`, `ChatTimerCodec` (a revision of 1 to 2^53 - 1, held in 64 bits; an invite's timer reads as absent past 2^31; a frame steps the revision by 1024 at most), `ReactionBody`, `EmojiRules`, `MessageDeleteBody` (100 ids, an invalid id skipped, then the duplicates), `ContactConfirmBody`, `ContactFingerprint` (`fp(did)`, the pair fingerprint, the 60 digits, the known tag and the confirm proof, over the two pairwise DIDs and never a ratchet key), `VerifyLinkCodec` (an invite-host `/v` link with the payload in the fragment: `decode`, `encode(mine:theirs:)`, `appearsIn` and `pointsAtVerification`), `InviteVerificationBody` (`known`, padded to a multiple of 32 and cut at 512, and `shown`), `KnownTags`; `MessageEditBody` is under Domain, since it needs `MessageText`; `Base64Url` reads the same strict alphabet | Done; every body is read against `control_frames_fixture.json` (47 frames and the member sections `message_timer`, `invite_timer`, `emoji`, `known`, `shown`) and written back to the bytes it came in as, except the frames the receiver shortens (an empty emoji, a delete's cap and duplicates); none of the five types is a bare type, so each leaves through the ratchet. The `timer` of a chat body (`ReplyToCodec.splitBody`, `bodyOf`, `isOverBudget`), of an attachment descriptor and of a group invite (`ChatTimerCodec.ofInvite`), and the `view_once` of a descriptor (`DescriptorRejection.viewOnce`, no thumbnail kept) are read on receipt and stored (`messages.ttl_secs`, `view_once`, the invite's `timer_secs` and `timer_rev`, the new group's `disappear_secs` and `disappear_rev`), read against the `view_once` section too (`AttachmentDescriptorCodecTests`); the writers refuse what Android's `frameOf` refuses (`MessageDeleteBody.init(ids:)` is nil for none or more than 100, `chunks(of:)` splits a selection) and `MessageEditBody.encoded()` drops the preview that takes the body over the chat budget. The `chat-timer` frame is written (`ChatTimerCodec.frameOf`, from the control outbox) and a chat body's `timer` is written (`ReplyToCodec.bodyOf`) and adopted on receipt. The fingerprint derivations are read against the `fingerprints` section, and the `known` and `contact-confirm` writers are ported (`ContactConfirmBody.frameOf`, from the control outbox). The parked ops are kept for a reaction and an edit whose message has not arrived | ControlCodecsTest, ControlFramesFixtureTest | ControlFramesFixtureTests, ContactVerificationCodecsTests, MessageEditBodyTests, RatchetWireTests (`controlFramesAreNeverBare`), RatchetSealerTests (`controlFramesAreSealed`) |
| Control frame handler (the five types) | `domain/control/handler/IncomingControlFrameHandler.kt` and the four handlers behind it, `domain/control/ControlFrameSender.kt` | `IncomingControlFrameHandler`, `ControlFrameSender` (NyxDomain, `Control`), registered as `control_frame_handler` after fetch-status | Partial: the frame is read, its proven sender resolved to a direct or group chat (a contact-confirm to a direct one only) and settled, so the journal ACKs it; the `chat-timer` frame is applied (adoption by `ChatTimerCodec.supersedes`, within a jump of 1024, with its system line, in one transaction), and a chat message or an attachment descriptor from a sender with a tombstone is dropped before it is stored; reactions and edits are applied too (U26, U27: last writer wins on the sender's counter, an op for a message that has not arrived yet is parked in `message_pending_ops` and applied in the transaction that stores its target, none is parked once a tombstone exists); a `contact-confirm` goes to `ContactVerificationRepository.applyContactConfirm`, which matches its proof against the open camera scans of this device (the proof binds the scan's own DID and a scan younger than its code's 24 h) and verifies the chat in one transaction; a `message-delete` is applied by `MessageDeletionRepository.applyDelete` (see Select, forward and delete for everyone) | ControlFrameHandlersTest | ControlFrameSenderTests, IncomingControlFrameHandlerTests, ControlFramesInboundPipelineTests (each type journaled `DONE` and ACKed), WebSocketInitializerSessionTests (the registration) |
| Disappearing messages and view once | `domain/message/usecase/RunMessageExpiryUseCase.kt`, `domain/control/usecase/SetChatTimerUseCase.kt`, `data/repository/MessageLifetimeRepositoryImpl.kt`, `ControlOutboxRepositoryImpl.kt`, `MessageControlRepositoryImpl.kt`, `ui/chat/components/ChatTimerSheet.kt`, `ui/attachmentviewer/ViewOnceScreenGuard.kt` | `RunMessageExpiryUseCase`, `SetChatTimerUseCase`, `FlushControlOutboxUseCase`, `OpenViewOnceUseCase`, `ConsumeViewOnceUseCase` (NyxDomain); `MessageLifetimeRepositoryImpl`, `ControlOutboxRepositoryImpl`, `MessageControlRepositoryImpl`, `NaviaControlWire` (NyxData); `MessageControlOutboxStore` and the lifetime and tombstone queries of `MessageStore` (NyxPersistence); `ChatTimerSheet`, `SystemLineText`, `ViewOnceBubble`, `ViewOnceCaptureGuard` (FeatureChat, FeatureAttachmentViewer) | Done. The control outbox keeps a dirty flag per chat and recipient and rebuilds the frame at flush (after the rosters and before the failed messages, and again when a ratchet session is ready); a timer is last-writer-wins by revision; a message's clock starts at the send for ours and at the read for a received one, and only while the chat is on screen (`onScreenStarted`/`onScreenStopped` gate the read marking); the sweep removes due rows with a 35-day tombstone, blanks the snippet of quotes of them and cleans the files after the commit, and holds back a message whose item is in transfer. A whistle thread keeps no timer on the wire. A message sent again after its clock started (a ratchet resend of an older row) goes out under its own lifetime, one revision below the chat's setting when that differs, and with no timer when no revision lies below (`MessageRepositoryImpl.timerFor`), as Android's `timerFor` does. `MessageStore.stampLifetime` starts a clock only on a row that has not gone out (`SENDING` or `FAILED`), so it never moves the lifetime of a `SENT`, `DELIVERED` or `READ` row. After a resend of history to a direct peer, `RatchetSessionsImpl` owes the peer the chat's current timer (`ControlOutboxRepository.owePeerTimer`: one `TIMER` row per direct chat of the pair that has had a timer set, no system line, no change to the chat), so a peer restored from an old backup lands on the setting whatever order the frames arrive in. View once is one photo or video with no caption in a direct chat or group; the look is one compare-and-set on `viewed_at` before the item is decrypted, the item is consumed on close, stop or lock, and a backlog sweep finishes a look a kill left open. **Difference:** iOS has no `FLAG_SECURE`. The viewer draws nothing while its scene is captured (recording, mirroring, AirPlay), counting an unknown capture state as captured, and ends the look when the app goes to the background; a screenshot cannot be refused and the app hears of it only afterwards, and a camera pointed at the screen sees what the screen shows. Schema stays at version 6. | RunMessageExpiryUseCaseTest, SetChatTimerUseCaseTest, ControlOutboxRepositoryImplTest, MessageLifetimeRepositoryImplTest, ViewOnceScreenGuardTest | RunMessageExpiryUseCaseTests, ControlOutboxUseCasesTests, ControlOutboxRepositoryImplTests, MessageLifetimeRepositoryImplTests, MessageStoreLifetimeTests, MessageStoreResendTests, IncomingChatMessageHandlerTests, IncomingAttachmentMessageHandlerTests, SendAttachmentsUseCaseTests, MessageRepositoryImplLifetimeSendTests, WebSocketInitializerOutboxSweepTests, ChatViewModelLifetimeTests, AttachmentViewerViewOnceTests, ViewOnceScreenGuardTests, ChatRowsTests, SystemLineTextTests, SystemLineTests |
| Select, forward and delete for everyone (U12, U13, U17; nyx-android's whistles protocol) | `domain/control/MessageDeleteCodec.kt`, `domain/chat/usecase/DeleteMessagesUseCase.kt`, `data/repository/MessageDeletionRepositoryImpl.kt`, `data/repository/ControlOutboxRepositoryImpl.kt` (the `DELETE` kind), `domain/chat/ForwardRules.kt`, `domain/chat/usecase/ForwardMessagesUseCase.kt`, `data/repository/ForwardAttachmentRepositoryImpl.kt`, `AttachmentFileStore.copyOf`, `ui/chat/selection/*` (`MessageSelectionRules`, `MessageSelectionViewModel`, `ForwardPickerViewModel`, `MessageActionBar`, `DeleteMessagesSheet`, `ForwardPickerSheet`, `SelectableMessage`), `ChatRows.kt` (the deleted message and its quote), `ChatListPreview.kt` | `MessageDeleteBody.frameOf(from:to:id:)`, `MessageDeletionRepository` and `MessageDeletionRepositoryImpl` (`applyDelete`, `deleteForMe`, `deleteForEveryone`), `DeleteMessagesUseCase`, `ControlOutboxKind.delete` flushed by `ControlOutboxRepositoryImpl.flushDeletes`, `MessageStore.markErased` and its helpers, `MessageControlOps` (the tombstone and quote helpers the sweep and the delete share), `LeaveGroupUseCase` (flushes the outbox for up to 5 s first), `IncomingControlFrameHandler` (applies a `message-delete`), `ForwardRules`, `ForwardMessagesUseCase`, `ForwardAttachmentRepository` and `ForwardAttachmentRepositoryImpl`, `AttachmentFileStore.copyOf`, and in FeatureChat `Selection/`: `MessageSelectionRules`, `MessageSelectionViewModel`, `ForwardPickerViewModel`, `ChatSelection` (built by the shell for each chat entry and passed to `ChatScreen`, so `ChatViewModel` is untouched), `MessageActionBar`, `DeleteMessagesSheet`, `SelectableMessage`, `ForwardPickerSheet`; `ChatRow.MessageRow.deleted`, `QuoteUi.deleted`, `DeletedBody`, and the deleted case of `ChatListPreview.attachmentPreviewKey` | Done; a delete from a peer erases a message of its author in place, once (a compare-and-set on `deleted_at`), and tombstones an id not stored; a delete for me removes the row and tombstones a received message for 35 days; a delete for everyone is all or nothing, owes one `DELETE` row per message and recipient, and is sent in chunks of 100 ids on an ACK. A deleted message leaves no trace in the chat: the row stays in the database as an invisible marker with its content wiped, so a late edit or reaction is dropped and a re-delivered original is not stored again, but the chat draws no row and no line for it, the list preview, unread count and search skip it, and a quote of it reads as an unavailable original. The UI promises no secure deletion. A forward is new messages of ours through the normal send path, an attachment message made again from a copy of the local ciphertext under a new key and a new upload. Long press enters selection, a tap toggles, the count and Select all are in the top bar (`SelectionTopBar`), Copy goes through `SensitivePasteboard`. Deliberately not ported: Android's whistle-blob deletion branch of the delete, which cannot run (a peer's delete never names a message of ours that holds a whistle blob, and delete for everyone refuses a whistle thread); `LeaveGroupUseCase` and the sweep share `MessageControlOps` where Android keeps private copies | MessageDeletionRepositoryImplTest, ControlOutboxRepositoryImplTest (the delete cases), ForwardMessagesUseCaseTest, ForwardAttachmentRepositoryImplTest, ForwardPickerViewModelTest, MessageSelectionRulesTest, MessageSelectionViewModelTest, ChatRowsTest (deleted), LeaveGroupUseCaseTest | MessageDeletionRepositoryImplTests, ControlOutboxRepositoryImplTests (the `DELETE` cases), IncomingControlFrameHandlerTests (`appliesADelete`, `ignoresADelete`, `failedDelete`), DeleteMessagesUseCaseTests, ForwardMessagesUseCaseTests, ForwardRulesTests, ForwardAttachmentRepositoryImplTests, AttachmentFileStoreTests (`copiesAFile`), ForwardPickerViewModelTests, MessageSelectionRulesTests, MessageSelectionViewModelTests, ChatRowsTests (deleted), ChatListPreviewTests (deleted), MessageRepositoryImplDeletedTests, GroupUseCasesTests (`flushesFirst`), ControlFramesFixtureTests (`sendsAMessageDelete`). Not ported: `MessageSelectionUiTest` (Compose gestures; the long press and the tap layer are SwiftUI gestures with no host test) |
| `features` | `data/attachments/PeerFeaturesCodec.kt`, `domain/attachment/OwnFeatures.kt`, `domain/attachment/model/PeerFeatures.kt` and `AttachmentKind.kt` | `PeerFeaturesCodec` (an organisation accept's `features` and `attachments` members only), `OwnFeatures` (`receive` only), `PeerFeatures`, `AttachmentCapabilities`, `AttachmentKind`, `FeaturesLimits` | Done | PeerFeaturesCodecTest | PeerFeaturesCodecTests, PeerFeaturesTests |
| `attachment` descriptor | `data/attachments/AttachmentDescriptorCodec.kt`, `data/attachments/BlobId.kt` | `AttachmentDescriptorCodec`, `AttachmentDescriptor`, `AttachmentDescriptorItem`, `BlobId` | Done | AttachmentDescriptorCodecTest | AttachmentDescriptorCodecTests |
| Filenames of received files | `data/attachments/crypto/FilenameSanitizer.kt` | `FilenameSanitizer` | Done | FilenameSanitizerTest | FilenameSanitizerTests |
| JPEG frame header (a thumbnail's check) | `MediaSniffer.jpegFrame` in `data/attachments/crypto/MediaSniffer.kt` | `JpegFrame.read`, which NyxBlobCrypto's `MediaSniffer.jpegFrame` calls | Done | MediaSnifferTest (its three JPEG frame cases) | JpegFrameTests |

The rest of `MediaSniffer`, content sniffing, is in NyxBlobCrypto (see Attachments). Not ported
here: the handlers' and repositories' lookups, authentication checks and storage, and the
envelope around a body (`id`, `type`, `from`, `to`), which belong to the transport and data
streams.

## Directory

The signed organisation directory (nyx-android's whistles protocol), in `NyxProtocol` (NyxCore,
`Sources/NyxProtocol/Directory`): what turns the bytes the mediator serves into the organisations
the app may show and open a whistle to, as nyx-android's `data/directory` does, and the mediator
origin those bytes and every logo come from. nyx-android paths are under
`app/src/main/java/com/nyx/nyxchat`. `directory_fixture.json` in `Packages/NyxCore/Tests/Fixtures`
is the mediator's directory vector, written by its signer, byte for
byte, as nyx-android's `app/src/test/resources/directory_fixture.json` is; `DirectoryFixtureTests` checks it against its `PROVENANCE.md` row, and the tests'
`DirectoryFixture` reads it as nyx-android's `DirectoryFixture.kt` does.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Canonical bytes | `data/directory/JsonCanonicalizer.kt` (`JsonCanonicalizationException`) | `JsonCanonicalizer`, `JsonCanonicalizationError` | Done | JsonCanonicalizerTest | JsonCanonicalizerTests |
| Signature and trust anchors | `data/directory/Ed25519Verifier.kt`, `DirectoryTrustAnchors.kt`; `java.util.Base64.getUrlDecoder()` | `Ed25519Verifier` (`Ed25519Verifying`), `DirectoryTrustAnchors`; `Base64Url.decodeLeniently` | Done | Ed25519VerifierTest | Ed25519VerifierTests, Base64UrlTests |
| Verified document | `data/directory/SignedDirectoryVerifier.kt` (`VerifiedDirectoryDocument`, `DirectoryRejectedException`); `domain/whistle/model/Organization.kt` (`Organization`, `OrganizationVerification`, `OrgDirectory`); Kotlin's `lowercase()` | `SignedDirectoryVerifier`, `VerifiedDirectoryDocument`, `DirectoryRejectedError`; `Organization`, `OrganizationVerification`, `OrgDirectory`; `AndroidText.lowercase` | Done | SignedDirectoryVerifierTest | SignedDirectoryVerifierTests, AndroidTextTests |
| Expiry | `SignedDirectoryVerifier.kt` (`verify(..., freshAt)`, `DirectoryExpiredException`, `parseDirectoryTimestamp`); `Organization.kt` (`OrgDirectory.expiresAt`, `isExpired`, `DIRECTORY_CLOCK_SKEW_MS`); `OrgDirectoryDataSource.kt` and `OrgDirectoryRepositoryImpl.kt` (`DirectoryClock`); `AppError.DirectoryExpired`, `WhistleError.DIRECTORY_EXPIRED` | `SignedDirectoryVerifier.verify(bodyBytes:mediatorOrigin:minVersion:freshAt:)`, `DirectoryRejectedError.expired`, `parseDirectoryTimestamp`; `OrgDirectory.expiresAt`, `isExpired(nowMillis:)`, `clockSkewMillis`; the data source and the repository take a `NyxClock` where Android's take a `DirectoryClock`; `AppError.directoryExpired`, `WhistleError.directoryExpired` | Done | SignedDirectoryVerifierTest, DirectoryTimestampTest, OrgDirectoryDataSourceTest, OrgDirectoryRepositoryImplTest, OrgDirectoryCacheTest | SignedDirectoryVerifierTests, DirectoryTimestampTests, OrgDirectoryDataSourceTests, OrgDirectoryRepositoryImplTests, OrgDirectoryCacheTests |
| Mediator origin | `data/directory/MediatorOrigin.kt` (`MediatorOriginConfig`); Android's `java.net.URI` | `MediatorOrigin`, `MediatorOriginError`, `MediatorOriginConfig`; `JavaURI` | Done | MediatorOriginTest | MediatorOriginTests |

The fetch, the stored signed copy and its re-check, and the highest version seen are NyxData's:
`OrgDirectoryDataSource`, `OrgDirectoryCache` and `OrgDirectoryRepositoryImpl` (see Data). The
tests' `DirectoryFixture` is NyxCore's `NyxFixtures` target (`Tests/Support`), which the data
layer's tests read it from too. Not ported here: what fills `MediatorOriginConfig` in, which the
composition root does.

## Domain

The models, ports and use cases of `NyxDomain` (NyxLogic), from nyx-android's `domain/`: plain value
types, the protocols the data layer implements, and the use cases and handlers of the chat areas.
The security use cases and `AppLockTimeout` are under Security below.
nyx-android paths are under `app/src/main/java/com/nyx/nyxchat/domain`.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Models | `domain/model/**`, `domain/*/model/**` but `InboundBodySize` (Transport) and `Organization.kt` (Directory) | `NyxDomain/Model` | Done | MessageIdTest, MessageTextTest, AttachmentSendAvailabilityTest, WhistleAttachmentWarningTest | MessageIdTests, MessageTextTests, AttachmentSendAvailabilityTests, WhistleAttachmentWarningTests, PeerAttachmentSupportTests, AttachmentModelTests, PendingConnectionTests, MessageModelTests, ConversationModelTests, UserModelTests, WhistleAndGroupModelTests, KotlinRulesTests |
| Repository interfaces | `domain/repository/**`, `domain/*/repository/**` | `NyxDomain/Repository` | Done | | |
| Lock deadline check | `domain/auth/LockDeadlineCheck.kt` | `LockDeadlineCheck`, in `Auth/` (the control plane and the AUTH take it) | Done | | |
| Ports | `auth/PinProtector`, `notification/IncomingNotifier`, `IncomingNotificationsClearer`, `WakeNotifier`, `NotificationPermissionPrompter`, `message/AppVisibility`, `qr/QrCodeRenderer`; Coil's `NyxAttachmentFetcher` and `AttachmentViewException` (`data/attachments/view`) | `NyxDomain/Port`; `AttachmentImageLoading` and `AttachmentViewError` | Done | | |
| Key ports | `data/crypto/Argon2Kdf.kt`, `data/navia/Argon2Params.kt`; `DatabaseEncryptionHelper.getDatabasePassphrase`, which `DatabaseModule` takes as a class; `domain/auth/PinProtector.kt`, `BiometricVault.kt`, `DatabaseLock.kt` | `Argon2Kdf`, `Argon2Params` (`Port/Argon2Kdf.swift`), `DatabasePassphraseProvider` (`getDatabasePassphrase()`, `openEncryptedDatabase(_:)`; `KeyGate` implements it), `PinProtector` (`protect(pin:)`, `commit()`, `hasVault()`, `hasCommittedVault()`) and `PinProtectorError`, in `Port/`; `BiometricVault` and `DatabaseLock` (`openForSession()`, `closeForLock()`), in `Auth/` | Done | | NaviaArgon2KdfTests, KeyVaultTests, BiometricVaultImplTests, NyxDatabaseLockTests |
| Key gate | `auth/KeyGate.kt`, `auth/KeyGateClosedException.kt`, `auth/UnwrappedKeys.kt` | `KeyGate` (`Site`, `load`, `open`, `close`, `dbPassphrase`, `naviaSeed`, `snapshot`, `requireOpen`, `checkCount`, `refusalCount`), `KeyGateClosedError`, `KeyGateNoKeysError`, `UnwrappedKeys`, in `Auth/` (see Keys) | Done | KeyGateTest | KeyGateTests, UnwrappedKeysTests |
| Authentication state | `auth/AuthenticationStateManager.kt`, `auth/AppLockCleanup.kt`, `auth/SessionUsableCheck.kt` | `AuthenticationStateManager`, `AppLockCleanup` (`onLocked()` and `finishAfterLock()`), `SessionUsableCheck`, in `Auth/` | Done but `EngagedCallHook` (calls) | AuthenticationStateManagerTest | AuthenticationStateManagerTests (all but eleven; see Authentication state below) |
| Auth use cases | `auth/usecase/**` | `ClearExpiredLockoutUseCase`, `EnableBiometricsUseCase`, `GetPinAttemptInfoUseCase`, `SetupPinUseCase`, `ValidatePinUseCase` (`NyxDomain/Auth/AuthUseCases.swift`); Android's biometric use cases (`EnrollBiometricWrapUseCase`, `HasBiometricBlockUseCase`, `PrepareBiometricEnrolCipherUseCase`, `PrepareBiometricUnlockUseCase`, `RemoveBiometricBlockUseCase`, `UnlockWithBiometricUseCase`) are not ported: the view models call `BiometricVault` directly | Done | ClearExpiredLockoutUseCaseTest, EnableBiometricsUseCaseTest, GetPinAttemptInfoUseCaseTest, SetupPinUseCaseTest, ValidatePinUseCaseTest | ClearExpiredLockoutUseCaseTests, EnableBiometricsUseCaseTests, GetPinAttemptInfoUseCaseTests, SetupPinUseCaseTests (in NyxSecurityTests, over the real `KeyVault`), ValidatePinUseCaseTests, AuthPassThroughUseCaseTests |
| Onboarding | `onboarding/usecase/**`, `onboarding/model/StartDestination.kt` | `CompleteOnboardingUseCase`, `GetStartDestinationUseCase`, `SaveUserProfileUseCase` (`NyxDomain/Onboarding`); `StartDestination` in `Model` | Done | CompleteOnboardingUseCaseTest, GetStartDestinationUseCaseTest, SaveUserProfileUseCaseTest | CompleteOnboardingUseCaseTests, GetStartDestinationUseCaseTests, SaveUserProfileUseCaseTests |
| User | `user/usecase/**`, `avatar/usecase/GenerateAvatarUseCase.kt` | `GetUserProfileUseCase`, `UpdateDisplayNameUseCase`, `GenerateAvatarUseCase` (`NyxDomain/User`); like Android's, nothing calls `GenerateAvatarUseCase` yet, and where Android's `catch (e: Exception)` also turns a cancellation into an error result, iOS's lets `CancellationError` through | Done | UpdateDisplayNameUseCaseTest, GenerateAvatarUseCaseTest | UpdateDisplayNameUseCaseTests, GenerateAvatarUseCaseTests, AuthPassThroughUseCaseTests |
| Language | `language/usecase/**` | `GetAvailableLanguagesUseCase`, `SetLanguageUseCase` (`NyxDomain/Language`) | Done | GetAvailableLanguagesUseCaseTest, SetLanguageUseCaseTest | LanguageUseCaseTests |
| Settings switches | `push/usecase/GetBackgroundDeliverySettingUseCase.kt`, `SetBackgroundDeliveryModeUseCase.kt`, `notification/usecase/GetNotificationAccessUseCase.kt` | `GetBackgroundDeliverySettingUseCase`, `SetBackgroundDeliveryEnabledUseCase` (`NyxDomain/Push`; Android's takes a mode, off, Google or a UnifiedPush app, where iOS has the one switch), over `BackgroundDeliverySettingRepository` and `PushRegistrationRepository` as on Android; `GetNotificationAccessUseCase` (`NyxDomain/Notification`) | Done | BackgroundDeliverySettingUseCasesTest (its four Settings cases) | BackgroundDeliverySettingUseCasesTests |
| Session collaborators | `websocket/usecase/DisconnectWebSocketUseCase.kt`, `push/usecase/RemovePushRegistrationUseCase.kt`, `notification/usecase/ClearIncomingNotificationsUseCase.kt`, `notification/usecase/RequestNotificationPermissionUseCase.kt`, which the authentication state takes | The same names (`NyxDomain/WebSocket`, `NyxDomain/Push`, `NyxDomain/Notification`) | Done | DisconnectWebSocketUseCaseTest, ClearIncomingNotificationsUseCaseTest, RequestNotificationPermissionUseCaseTest | DisconnectWebSocketUseCaseTests, NotificationUseCaseTests, AuthPassThroughUseCaseTests |
| Socket use cases | `websocket/usecase/ConnectWebSocketUseCase.kt`, `GetServerDidUseCase.kt`, `ObserveWebSocketConnectionUseCase.kt`, `ReadvertiseReceiveDidsUseCase.kt` | `ConnectWebSocketUseCase`, `GetServerDidUseCase`, `ObserveWebSocketConnectionUseCase`, `ReadvertiseReceiveDidsUseCase` (`Summary`, `maxInFlight`, `readvertiseUntilCancelled()`) (`NyxDomain/WebSocket`), over `MediatorRoutingRepository` | Done. A connection that stays authenticated repeats the whole pass every 24 h plus up to 1 h at random (`AppConstants.Mediator.readvertiseInterval`, `readvertiseJitter`, the jitter drawn anew for each pass), as the mediator ends a DID's binding 90 days after its last advertise; the passes never overlap, the daily one waits for the pass in hand, and it ends with the connection. **Difference:** the pass still lists the whistle source, where Android's never lists whistle DIDs: Android's whistle links advertise by authenticating as them on every dial, and iOS has no Tor transport yet (see Navia: `navia-tor` waits for it), so its whistle DIDs travel over the main socket and need the pass | ConnectWebSocketUseCaseTest, GetServerDidUseCaseTest, ReadvertiseReceiveDidsUseCaseTest | ConnectWebSocketUseCaseTests, GetServerDidUseCaseTests, ObserveWebSocketConnectionUseCaseTests, ReadvertiseReceiveDidsUseCaseTests |
| Socket starter | `websocket/WebSocketInitializer.kt`, and the push trigger it runs, `push/usecase/SyncPushRegistrationUseCase.kt` | `WebSocketInitializer` (`start()`, `cleanup()`), with `collectLatest(_:_:)` (`NyxDomain/WebSocket`); and the push trigger `SyncPushRegistrationUseCase` (`NyxDomain/Push`) | Done | WebSocketInitializerSessionTest, WebSocketInitializerOutboxSweepTest, WebSocketInitializerReadvertiseTest, WebSocketInitializerPushRegistrationTest, FeaturesInboundPipelineTest, WhistleAcceptReceiptOrderingTest, BackgroundDeliverySettingUseCasesTest (its last case) | PushRegistrationUseCaseTests, WebSocketInitializerSessionTests, WebSocketInitializerOutboxSweepTests, WebSocketInitializerReadvertiseTests (all but one) and WebSocketInitializerPushRegistrationTests (all but one; see Socket starter below); FeaturesInboundPipelineTests, WhistleAcceptReceiptOrderingTests (NyxDataTests) |
| Use case protocols | `UseCase.kt` | `UseCase`, `NoParamsUseCase`, `SyncUseCase`, `NoParamsSyncUseCase` (`NyxDomain/UseCase`) | Done | | |
| Attachment seam of the send path | `data/attachments/transfer/OutgoingAttachments.kt` (`OutgoingAttachments`, `AttachmentPayload`, `StaleAttachments`, `ResendStep`), `data/attachments/transfer/AttachmentDispatch.kt` | The same names, in `Port/OutgoingAttachments.swift`, so the message repository of NyxData and the transfer layer of NyxAttachments meet in the domain | Done; NyxAttachments' `RoomOutgoingAttachments` implements `OutgoingAttachments` (see Attachments) | | MessageRepositoryImpl*Tests, through `FakeOutgoingAttachments`; MessageRepositoryImplAttachmentTests, through the real `RoomOutgoingAttachments` |
| Navia lifecycle | `usecase/navia/NaviaInitializer.kt` | `NaviaInitializer` | Done | NaviaInitializerTest | NaviaInitializerTests (all but the two `UnsatisfiedLinkError` tests and `cleanupOnLogout resets to Uninitialized even when close throws`; see Navia lifecycle below) |
| Reply (domain) | `domain/model/Message.kt` (`replyTo`), `SendMessageParams.replyTo`, `GetChatMessagesUseCase.existingIds`, `IncomingChatMessageHandler`'s split of the body | `Message.replyTo` (a `ReplyTo`, where the stored row has the id and the quote apart), `SendMessageParams.replyTo`, `GetChatMessagesUseCase.existingIds(conversationId:ids:)`, `MessageRepository.existingMessageIds`, and the handler's `ReplyToCodec.splitBody`; `MessageRepositoryImpl` sends a reply as the object body (`ReplyToCodec.bodyOf`), and resends it unchanged | Done | SendMessageUseCaseTest, GetChatMessagesUseCaseTest, IncomingChatMessageHandlerTest, MessageRepositoryImplOutboxTest | SendMessageUseCaseTests, GetChatMessagesUseCaseTests, IncomingChatMessageHandlerTests, MessageRepositoryImplReplyTests, MessageRepositoryImplLinkPreviewTests, NaviaManagerTests (`packMessage passes an object body to Navia as its JSON text, id and all`) |
| Link previews (domain) | `domain/model/Message.kt` (`linkPreview`), `SendMessageParams.linkPreview`, `domain/linkpreview/LinkPreviewSource.kt`, `LinkPreviewSettingRepository.kt`, `usecase/BuildLinkPreviewUseCase.kt`, `GetLinkPreviewEnabledUseCase.kt`, `SetLinkPreviewEnabledUseCase.kt`, `ReplyToCodec.isOverBudget`, `SendMessageUseCase` and `IncomingChatMessageHandler`'s treatment of a preview | `Message.linkPreview`, `SendMessageParams.linkPreview`, `LinkPreviewSource`, `LinkPreviewSettingRepository`, `BuildLinkPreviewUseCase` (`Params`, whose description names no address), `GetLinkPreviewEnabledUseCase`, `SetLinkPreviewEnabledUseCase` (`NyxDomain/LinkPreview`), and `ReplyToCodec.isOverBudget` as an extension in NyxDomain (`ReplyToCodec+Budget.swift`), where it needs `MessageText`; a body that cannot be serialised counts as over budget. The settings repository `throws` where Android's is synchronous and cannot fail, and `BuildLinkPreviewUseCase` fails closed: a setting that cannot be read is no consent to load a page | Done | BuildLinkPreviewUseCaseTest, SendMessageUseCaseTest, IncomingChatMessageHandlerTest | BuildLinkPreviewUseCaseTests, ReplyToBudgetTests, SendMessageUseCaseTests, IncomingChatMessageHandlerTests |
| Chat | `chat/usecase/**`, `chat/handler/IncomingChatMessageHandler.kt` | `SendMessageUseCase`, `GetChatMessagesUseCase` (with `searchablePage` and `SearchableMessage`), `MarkMessagesAsReadUseCase`, `GetConversationByIdUseCase`, `IncomingChatMessageHandler` (`NyxDomain/Chat`) | Done | SendMessageUseCaseTest, GetChatMessagesUseCaseTest, GetConversationByIdUseCaseTest, IncomingChatMessageHandlerTest | SendMessageUseCaseTests, GetChatMessagesUseCaseTests, MarkMessagesAsReadUseCaseTests, GetConversationByIdUseCaseTests, IncomingChatMessageHandlerTests |
| Chat list | `chats/usecase/**` | `GetConversationsUseCase`, `FilterConversationsUseCase`, `SearchConversationsUseCase` (`NyxDomain/Chats`) | Done | FilterConversationsUseCaseTest, SearchConversationsUseCaseTest | FilterConversationsUseCaseTests, SearchConversationsUseCaseTests |
| Conversations | `conversation/usecase/**` | `CreateConversationUseCase`, `GetConversationForContactUseCase`, `ObserveUnreadCountUseCase`, `SetConversationMutedUseCase`, `DeleteConversationUseCase` (`NyxDomain/Conversation`) | Done | CreateConversationUseCaseTest, DeleteConversationUseCaseTest, GetConversationForContactUseCaseTest, ObserveUnreadCountUseCaseTest, SetConversationMutedUseCaseTest | CreateConversationUseCaseTests, DeleteConversationUseCaseTests, GetConversationForContactUseCaseTests, ObserveUnreadCountUseCaseTests, SetConversationMutedUseCaseTests |
| Contacts | `contact/usecase/**` | `GetAllContactsGroupedUseCase`, `GetSelectedContactsUseCase`, `ToggleContactSelectionUseCase`, `StartChatWithSelectedContactsUseCase` (`NyxDomain/Contact`) | Done | GetAllContactsGroupedUseCaseTest, StartChatWithSelectedContactsUseCaseTest, ToggleContactSelectionUseCaseTest | GetAllContactsGroupedUseCaseTests, StartChatWithSelectedContactsUseCaseTests, ToggleContactSelectionUseCaseTests |
| Search | `search/usecase/**` | `GetRecentContactsUseCase`, `SearchPeopleUseCase`, `SearchMessagesUseCase` (`NyxDomain/Search`) | Done | GetRecentContactsUseCaseTest, SearchPeopleUseCaseTest, SearchMessagesUseCaseTest | GetRecentContactsUseCaseTests, SearchPeopleUseCaseTests, SearchMessagesUseCaseTests |
| Messages | `message/DeferredReceipts.kt`, `message/handler/IncomingDeliveredReceiptHandler.kt`, `message/usecase/**` | `DeferredReceipts`, `IncomingDeliveredReceiptHandler`, `ResendMessageUseCase`, `RetryFailedMessagesUseCase` (`NyxDomain/Message`) | Done | DeferredReceiptsTest, IncomingDeliveredReceiptHandlerTest, ResendMessageUseCaseTest, RetryFailedMessagesUseCaseTest | DeferredReceiptsTests, IncomingDeliveredReceiptHandlerTests, ResendMessageUseCaseTests, RetryFailedMessagesUseCaseTests |
| Network | `network/usecase/**`; `websocket/usecase/RequireConnectionUseCase.kt` | `ConnectionIndicator`, `ObserveConnectionIndicatorUseCase` (`NyxDomain/Network`), `RequireConnectionUseCase` (`NyxDomain/WebSocket`) | Done (see Platform differences, Offline) | ObserveConnectionIndicatorUseCaseTest, RequireConnectionUseCaseTest | ObserveConnectionIndicatorUseCaseTests, RequireConnectionUseCaseTests |
| Invites | `invite/handler/**`, `invite/usecase/**` | `IncomingInvitationHandler`, `InvitationPrompter`, `ProcessIncomingInvitationUseCase`, `ProcessInviteAcceptUseCase`, `AcceptInvitationUseCase`, `SendAuthMessageUseCase`, `SendInviteMessageUseCase`, `GeneratePairwiseDidUseCase`, `GenerateInviteQrCodeWithRetryUseCase`, `ResumeUnconfirmedInviteAcceptsUseCase` (`NyxDomain/Invite`) | Done | IncomingInvitationHandlerTest, ProcessIncomingInvitationUseCaseTest, ProcessInviteAcceptUseCaseTest, AcceptInvitationUseCaseTest, SendInviteMessageUseCaseTest, GeneratePairwiseDidUseCaseTest, GenerateInviteQrCodeWithRetryUseCaseTest, ResumeUnconfirmedInviteAcceptsUseCaseTest | IncomingInvitationHandlerTests, ProcessIncomingInvitationUseCaseTests, ProcessInviteAcceptUseCaseTests, AcceptInvitationUseCaseTests, SendInviteMessageUseCaseTests, SendAuthMessageUseCaseTests, GeneratePairwiseDidUseCaseTests, GenerateInviteQrCodeWithRetryUseCaseTests (all but `successful but null link returns Error without rendering`; see Invite and group results below), ResumeUnconfirmedInviteAcceptsUseCaseTests |
| QR | `qr/usecase/**`; `ui/error/QrErrorProvider.kt` | `CheckCameraHardwareUseCase`, `GetCameraPermissionStateUseCase`, `RequestCameraPermissionUseCase`, `StartQrScanningUseCase`, `StopQrScanningUseCase`, `ValidateConnectionCodeUseCase` (`NyxDomain/Qr`), each a `UseCase` whose error types keep Android's names; `QrErrorProvider` and `QrErrorProviderImpl` (`NyxDomain/ViewModel`), the QR screens' banner messages (`BannerMessage`, a string resource and its arguments, never text), 64 of which wait for a reader, as in Android's `Channel.BUFFERED`; `InviteQrPayload` (`NyxDomain/Invite`), the `org.json` reading of an invite QR code the feature modules cannot do themselves, over NyxProtocol's `JSONObject` and its `getString`; `GenerateInviteQrCodeWithRetryUseCase` conforms to `UseCase`; `QrImageReader` and `ReadQrFromImageUseCase` (the code of a picked image), `ShareInviteQrImageUseCase` (the 1024 px PNG of an invite code), `PendingInviteStore` (the invite link that waits for its confirmation, in memory only), `UnpaidCodeStore` (the word-code requests that wait for a subscription, in memory only: Android keeps them in `QrScanViewModel`, which outlives a lock there) and the sanitizer `DisplayNameSanitizer` and codec `InviteLinkCodec` (`NyxProtocol/Bodies/Invite`) | Done | CheckCameraHardwareUseCaseTest, GetCameraPermissionStateUseCaseTest, ValidateConnectionCodeUseCaseTest (all but `execute returns error when repository throws exception`: the iOS repository answers an `AppResult` and cannot throw) | CheckCameraHardwareUseCaseTests, GetCameraPermissionStateUseCaseTests, ValidateConnectionCodeUseCaseTests, QrScanningUseCasesTests, ShareInviteQrImageUseCaseTests, ReadQrFromImageUseCaseTests, PendingInviteStoreTests, UnpaidCodeStoreTests, InviteLinkCodecTests, DisplayNameSanitizerTests, InviteQrPayloadTests, QrErrorProviderImplTests, GenerateInviteQrCodeUseCaseConformanceTests, JSONObjectGetStringTests (in NyxProtocolTests) |
| Whistles | `whistle/handler/IncomingWhistleMessageHandler.kt`, `whistle/usecase/**` | `IncomingWhistleMessageHandler`, `OpenWhistleUseCase`, `CloseWhistleUseCase`, `RefreshOrgDirectoryUseCase`, `ObserveOrgDirectoryUseCase` (`NyxDomain/Whistle`) | Done | IncomingWhistleMessageHandlerTest, OpenWhistleUseCaseTest | IncomingWhistleMessageHandlerTests, OpenWhistleUseCaseTests, WhistlePassThroughUseCaseTests |
| Attachments | `attachment/MediaLimits.kt`, `attachment/handler/**`, `attachment/usecase/**` (`FeaturesLimits.kt` and the rest of `OwnFeatures.kt` are under Protocol above) | `MediaLimits`, `IncomingAttachmentMessageHandler`, `IncomingFetchStatusHandler`, `SendAttachmentsUseCase`, `ClassifyPickedAttachmentsUseCase`, `DownloadAttachmentUseCase`, `ExportAttachmentUseCase`, `CancelAttachmentSendUseCase`, `CancelAttachmentDownloadUseCase`, `ObserveAttachmentSendFailuresUseCase`, `ObserveWhistleAttachmentSupportUseCase`, `HasSentWhistleImageUseCase`, `OpenAttachmentPlayerUseCase`, `CloseAttachmentPlayerUseCase`, the voice recording use cases (`Observe`, `Start`, `Stop` and `DiscardVoiceRecordingUseCase`), and the camera ones (`StartCameraVideoUseCase`, `KeepCameraVideoUseCase`, `DiscardCameraVideoUseCase`, `KeepCapturedPhotoUseCase`, `DiscardCapturedPhotoUseCase`) (`NyxDomain/Attachment`) | Done | IncomingAttachmentMessageHandlerTest, IncomingFetchStatusHandlerTest, SendAttachmentsUseCaseTest, ClassifyPickedAttachmentsUseCaseTest, DownloadAttachmentUseCaseTest, ExportAttachmentUseCaseTest, CancelAttachmentSendUseCaseTest, CancelAttachmentDownloadUseCaseTest, ObserveAttachmentSendFailuresUseCaseTest | IncomingAttachmentMessageHandlerTests (all but `should enqueue only, so a failing download cannot touch the receipt`; see Whistles and attachments below), IncomingFetchStatusHandlerTests, SendAttachmentsUseCaseTests, ClassifyPickedAttachmentsUseCaseTests, DownloadAttachmentUseCaseTests, ExportAttachmentUseCaseTests, CancelAttachmentSendUseCaseTests, CancelAttachmentDownloadUseCaseTests, ObserveAttachmentSendFailuresUseCaseTests |
| Groups | `group/handler/IncomingGroupMessageHandler.kt`, `group/usecase/**` | `IncomingGroupMessageHandler`, `RetryPendingGroupFramesUseCase`, and in `Group/GroupUseCases.swift` `CreateGroupUseCase`, `SendGroupInviteUseCase`, `GetGroupInviteStandingUseCase`, `GetGroupMembersUseCase`, `GetGroupSendersUseCase`, `GetLeftGroupMemberNamesUseCase`, `ObserveGroupAdminUseCase`, `AskSuccessorUseCase`, `GetGroupsWeWereRemovedFromUseCase`, `GetPendingGroupInvitesUseCase`, `AcceptGroupInviteUseCase`, `RejectGroupInviteUseCase`, `LeaveGroupUseCase`, `RemoveGroupMemberUseCase` (`NyxDomain/Group`) | Done | IncomingGroupMessageHandlerTest, AcceptGroupInviteUseCaseTest, LeaveGroupUseCaseTest, RetryPendingGroupFramesUseCaseTest | IncomingGroupMessageHandlerTests, AcceptGroupInviteUseCaseTests, LeaveGroupUseCaseTests, RetryPendingGroupFramesUseCaseTests |

The domain takes the types nyx-android's domain shares with its codecs from NyxProtocol, which
it imports, so the data layer, which sees both modules, finds one type of each:
`JSONValue`, `JSONObject` and `JSONArray` (the `org.json` values its
handlers and ports take), `PeerFeatures`, `AttachmentCapabilities`, `AttachmentKind`,
`FeaturesLimits`, `OwnFeatures`, and
`WhistleCloseReason`, all under Protocol above, `Organization`,
`OrganizationVerification` and `OrgDirectory`, which `SignedDirectoryVerifier` builds, under
Directory above, and the handler document's `InboundBodySize`, under
Transport below, and `AckResult`, which `WebSocketRepository`'s sends answer. `MessageId` applies NyxProtocol's
`MessageIdRule`. `PeerAttachmentSupport` is the
domain's (`Model/Attachment/PeerAttachmentSupport.swift`). So are the invite and group types the
inbound pipeline wires and the app implements, `InvitationPrompter`, `IncomingInvitationHandler`,
`IncomingGroupMessageHandler`, `ResumeUnconfirmedInviteAcceptsUseCase` and
`RetryPendingGroupFramesUseCase`, which no other module declares, and the
whistle and attachment types: `MediaLimits`, the three
incoming handlers, and the use cases with their parameters and results (`ClassifyPickedAttachmentsParams`,
`ClassifiedPick`, `ClassifiedPicks`, `DownloadAttachmentParams`, `OpenAttachmentPlayerParams`,
`SendAttachmentsParams`, `CapturedPhotoParams`, `KeptCameraVideo`).

`MessageTextTest`'s `assertSame` is an equality check, since a Swift
string has no identity. Its check that `OpenWhistleUseCase.MAX_FIRST_MESSAGE_LENGTH` is the whistle
limit is `MessageTextTests`' check of `OpenWhistleUseCase.maxFirstMessageLength`.

Not ported here: `websocket/model/**` (`AckResult`, `NackCode`, `ControlResult`, `AdvertiseRequest`,
`AdvertiseAttrs`, `DidClass`, `WakeType`, `MediatorFeature`, `FrameTooLargeException`), which are
NyxProtocol's (S3.1), and which `MediatorRoutingRepository` and the socket use cases take from
there; `GroupInviteBody`, `GroupInviteAcceptBody` and `GroupMembersBody`,
message bodies that go with the protocol codecs; and everything of calls
(`call/**`, `auth/EngagedCallHook`). The use cases of the other areas (the rest of notifications
and push, and the rest) go with their streams.

Whistles and attachments: the tests of `domain/whistle/**` and `domain/attachment/**` are ported
under their names but one. `IncomingAttachmentMessageHandlerTest`'s `should enqueue only, so a
failing download cannot touch the receipt` has nothing to throw:
`AttachmentTransferRepository.onDescriptorStored(messageId:)` does not throw on iOS, and `should
store, notify, send the receipt and then enqueue, in that order` holds the receipt before the
hand-over. Where Android mocks `IncomingDeliveredReceiptHandler` and
`RequestNotificationPermissionUseCase`, which are a final class and a struct here, the tests run
the real ones over NyxTestSupport's fakes: a whistle accept's replay shows as the receipt handler's
lookup of the thread DID, and the first-transfer request as the access repository's read. The
order checks across fakes record into one `Timeline`. Android checks the log lines under
Robolectric's `ShadowLog` in debug builds only; iOS checks them through `RecordingLogSink` in every
build. The ports add tests of the cancellation branches, the error lines by type, the blank
organisation id and DID of `OpenWhistleUseCase`, and the whistle use
cases Android has no test of (`WhistlePassThroughUseCaseTests`).
One Android test that drives these handlers through the socket pipeline,
`domain/websocket/WhistleAcceptReceiptOrderingTest`,
builds `WebSocketInitializer` over the socket repository; it is ported with it, in NyxDataTests,
which links the socket manager (see Socket starter below).

Authentication state: `AuthenticationStateManagerTest`'s tests are ported under their names but
eleven, which have no iOS counterpart. Nine are about `EngagedCallHook`, which is not ported: `should
report no engaged call from the default hook`, `should close the session at once with the default
hook` (what `should mark the session locked at once and close it right after` pins without a
hook), `should lock but defer the close while a call is engaged`, `should keep the session open
when the PIN is entered during a deferred close`, `should close once when the user logs out during
a deferred close`, `should not let a deferred close of the previous lock end the session after a
second lock`, `should take the message notifications out of the shade once when the user logs out
during a deferred close`, `should leave the key gate open at the lock while an engaged call defers
the close, and close it when the call ends` and `should never close the key gate when a PIN cancels
the close an engaged call deferred`. The tenth, `should still end the session at logout when the
push removal throws`, has nothing to throw: `PushRegistrationRepository.removeRegistration()` does
not throw. The eleventh, `should still close Navia when the database close throws`, has nothing to
throw either: `DatabaseLock.closeForLock()` does not throw, as `NyxDatabase` logs a connection
that fails to close and wipes its passphrase all the same; the close's other step that can throw,
the socket's disconnect, is tested to leave the database and Navia closed
(`should still close Navia at the lock when the disconnect fails`). Six are adapted to the close
that follows the lock at once, the two about the unlock among them: `should not let a lock's close
zero the keys of a PIN that is being unlocked` runs the unlock behind a close that is still
closing Navia, and `should close after a failed unlock once the unlock gives up the session` locks
and then fails the unlock. The four others: `should cancel a running
cleanup and the deferred close when the PIN is entered` is `should cancel a running cleanup when
the PIN is entered`, with the close run by then; `should report the session closing from the lock
until the next PIN, except while a call is engaged` is `should report the session closing from the
lock until the next PIN`; `should leave the message notifications in the shade when the app locks`
locks without a call; and `should report the session open only while a PIN-opened session runs
unlocked with Navia up` closes and opens the real `NaviaInitializer`, where Android stubs
`isNaviaReady`. Two run on the cleanup's second half, where Android's cleanup suspends: the stuck
cleanup of `should close the session without waiting for a lock cleanup that never returns` and the
`CancellationError` of its own in `should run the other cleanups and the close when a cleanup's own
timeout fires` (Android's `TimeoutCancellationException`). The suite runs on the main actor over
the real `NaviaInitializer` and use cases and NyxTestSupport's fakes, and adds the tests named
under Platform differences. The database is `RecordingDatabaseLock`'s: the PIN's session start
opens it before `isAuthenticated` turns true, the close closes it after the inbound handlers and
before Navia, and `should close the database below Room after the inbound handlers and before
Navia on a lock and on a logout` is `should close the database after the inbound handlers and
before Navia on a lock and on a logout`.

Socket starter: the tests of `WebSocketInitializerSessionTest`,
`WebSocketInitializerOutboxSweepTest`, `WebSocketInitializerReadvertiseTest`,
`WebSocketInitializerPushRegistrationTest` and
`WhistleAcceptReceiptOrderingTest` are ported under their names but two. `WebSocketInitializerReadvertiseTest`'s `should log and swallow a pass that throws and keep
observing` has nothing to throw: `ReadvertiseReceiveDidsUseCase.readvertiseUntilCancelled()`
throws only its caller's cancellation, and the iOS use case is a struct, which no test can make
throw otherwise; the backstop's log line is pinned for the push pass instead.
`WebSocketInitializerPushRegistrationTest`'s `should register message wakes once notifications are
allowed after the connection's pass` runs the real `PushRegistrar` of NyxPush over a push state in
a temporary folder, behind the fake repository's pass (`RealPush`). Of `BackgroundDeliverySettingUseCasesTest`, only the last case, `should
bring the registration up to date on a connection, and remove it at logout`, is ported here
(PushRegistrationUseCaseTests); its four Settings cases, which test
`GetBackgroundDeliverySettingUseCase` and `SetBackgroundDeliveryEnabledUseCase`, are
BackgroundDeliverySettingUseCasesTests, with the Settings tab (F10).
Where Android mocks the authentication state, the sweeps' use cases, the
handlers and the announcer, the suites run the real ones over NyxTestSupport's fakes
(`SocketSessionFakes`): a session opens at a PIN and closes at a logout or after the app lock, and
each sweep step shows as its first read of a fake. The settle delays run on a `TestClock`. Where
Android's `startInitializer()` runs `runCurrent()`, a case whose connection never authenticates
waits until each connection observer has read the initial state
(`FakeWebSocketRepository.connectionReadersPastFirstValue`), and checks that no settle delay is
asked for within 100 ms of real time (`TestClock.sleepRequestCount`). Where Android checks that
nothing ran just before a settle delay ends (`advanceTimeBy` one millisecond short), iOS also
checks that the delay is still parked with its deadline at the delay (`TestClock.deadlines`): the
work the advance releases runs on other tasks, so a check of that work alone would pass even
with a shorter delay. The pipeline test runs
in NyxDataTests over the real `WebSocketManager`, `WebSocketRepositoryImpl` and inbound journal;
`WhistleAcceptReceiptOrderingTests` also checks that the
receipt behind the accept has not run while the accept waits. The suites add the tests of the
cancellation branches, `cleanup()`, the `KeyGate` at a PIN, the close after the app lock and the
push backstop's log line.

## Keys

The vault of the data keys, the keys that open it, the biometric key store and the encrypted
preferences, in `NyxSecurity/Keys`, `NyxSecurity/Biometrics` and `NyxSecurity/Pin` (NyxKit), with
the key gate and the keys in `NyxDomain/Auth`. nyx-android paths are under
`app/src/main/java/com/nyx/nyxchat`. Every store takes a `KeychainStoring`, so the tests run on
an in-memory one.

The model is Android's, not its mechanisms. Two random 32-byte keys, the SQLCipher key and
the Navia seed, are made once and exist only in the vault file, wrapped under a KEK that the PIN
derives on each use; nothing derived from the PIN is stored, and no KEK is, as a stored KEK would
bypass the PIN. `KeyGate` holds the keys from a successful unlock to the end of the session, and
`NyxDatabase` opens its pool with them and closes it at the lock (see Persistence). The unlock is
`KeyVault.unlockWithPin(_:)`, or the biometric key block read from the Keychain
(`BiometricVaultImpl`); both load the gate, and the session's start opens it. A gate that an
unlock loaded and the session did not open is emptied again (`AuthenticationStateManager`), and
the biometric block's `CFData` is zeroed once copied (`KeychainBiometricKeyStore`).

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Key gate | `domain/auth/KeyGate.kt`, `KeyGateClosedException.kt` | `KeyGate` (`Site`, `load`, `open`, `close`, `dbPassphrase`, `naviaSeed`, `snapshot`, `requireOpen`, `checkCount`, `refusalCount`), `KeyGateClosedError`, `KeyGateNoKeysError` (NyxDomain, `Auth/`); the gate is the `DatabasePassphraseProvider` | Done; `open()` throws with no keys loaded, where Android's `IllegalStateException` is the same refusal; the two sites are `databasePassphrase` and `naviaOpen`, and the check lives in the getters, with `requireOpen(.naviaOpen)` in `NaviaManager` only | KeyGateTest | KeyGateTests |
| Unwrapped keys | `domain/auth/UnwrappedKeys.kt` | `UnwrappedKeys` (`toBlock`, `fromBlock`, `copy`, `zero`, `isZero`), two `SecretBytes` | Done | | UnwrappedKeysTests |
| Vault file | `data/crypto/KeyVaultFile.kt` | `KeyVaultFile`, `VaultHeader`, `VaultFile` | Done; 121 bytes, `"NYXKV1" | flags | m_kib u32 BE | t | p | pinSalt[16] | pinNonce[12] | pinCt[80]`, flags `0x01` biometric and `0x04` committed, the 29-byte header with its flags byte zeroed as the associated data, byte for byte Android's up to the PIN block (`KeyVaultFileTests` pins a vector written from Android's layout); a cost outside Navia's bounds (m 8192...262144, t 1...10, p 1...4) is no vault; the file has no biometric block, only the flag | KeyVaultFileTest (six of its eight cases) | KeyVaultFileTests |
| PIN KEK | `data/crypto/PinKek.kt`, `data/security/KekMac.kt` | `PinKek`: `a` = Argon2id of the PIN's NFKC form, `h` = HMAC-SHA256 of `a` under the PIN key, KEK = HKDF-SHA256 of `a \|\| h` with the salt and `nyx-kek-v1` | Done; the cost is the header's, 64 MiB and 3 passes for a new vault, as Android's, with no low-RAM tier (the offline defence is the PIN key, not the cost); an unlock never makes a PIN key | PinKekTest (all but the low-RAM half of one case) | PinKekTests (literal KEKs computed with OpenSSL), KekEndToEndTests (a vault sealed under such a KEK opens through the real Navia Argon2) |
| Argon2 | `data/crypto/Argon2Kdf.kt`, `data/navia/Argon2Params.kt` | `Argon2Kdf`, `Argon2Params` (`NyxDomain/Port`), `NaviaArgon2Kdf` (NyxNavia, over `deriveKeyArgon2id` of Navia 1.6.0, off the caller's actor) | Done | | NaviaArgon2KdfTests (Navia's own known answer from `backup_export_test.rs`) |
| Key vault | `data/crypto/KeyVault.kt`, `domain/auth/PinProtector.kt` | `KeyVault` (`PinProtector`: `unlockWithPin`, `create`, `protect`, `commit`, `rewrapPin`, `hasVault`, `hasCommittedVault`), in `Application Support/vault/nyx_keyvault.bin` | Done; one instance for the process and one `AsyncLock` for every read-modify-write of the file; a write is a temp file with the file protection `complete`, `F_FULLFSYNC`, `rename` and a sync of the directory, and the directory is excluded from backups; a committed vault is never replaced (`PinProtectorError.committedVault`, where Android's `create` throws `IllegalStateException`); `create` draws new keys and deletes the stores no vault can open only when the gate holds none, and opens the gate, as Android's `create` does | KeyVaultTest, KeyVaultCommitTest | KeyVaultTests, KeyVaultCommitTests, KeyVaultProtectionTests |
| Biometric vault | `domain/auth/BiometricVault.kt`, `data/crypto/BiometricVaultImpl.kt`, `data/security/BiometricKeyWrap.kt`, `AndroidBiometricKeyWrap.kt` (the Keystore key `nyx_bio_wrap_key`) | `BiometricVault`, `BiometricUnlockPreparation`, `BiometricUnlockResult`, `BiometricUnlockGrant` (NyxDomain, `Auth/`), `BiometricVaultImpl`, `KeychainBiometricKeyStore`, `BiometricPrompting` (`LocalAuthenticationPrompt`) | Done; the 64-byte key block is a Keychain item behind `.biometryCurrentSet` and a passcode (see the table below), the vault file holds only the flag; the prompt is an explicit `LAContext.evaluatePolicy`, and the read of the item is made with the context that passed it; the view models call the vault directly, where Android has a use case for each of `hasBlock`, `prepareUnlock`, `unlock`, `enrol` and `removeBlock` | KeyVaultTest, KeyVaultCommitTest (the biometric cases) | BiometricVaultImplTests, KeychainBiometricKeyStoreTests |
| Database passphrase | `data/crypto/DatabaseEncryptionHelper.kt`, `SessionOpenHelper.kt` | `DatabasePassphraseProvider` (`openEncryptedDatabase(_:)`, which `KeyGate` implements), `NyxDatabase` (see Persistence) | Done; the passphrase is one of the vault's keys, and no salt or install id derives it; SQLCipher gets it in raw-key mode (`x'<64 hex>'`, `DatabasePassphrase.rawKeySpec`), so no PBKDF2 runs on a connection | | PassphraseLifetimeTests, NyxDatabaseLockTests |
| User preferences | `data/local/preferences/UserPreferences.kt` (EncryptedSharedPreferences `user_prefs`, and `storedPinAttemptInfo`, the load of the PIN attempts), `PinAttemptManager.AttemptInfo` (its stored fields) | `SecurePreferences`, `PinAttemptRecord`; `StoredPinAttemptInfoTests` runs Android's decode cases through a `SecurePreferences` over a Keychain item, where Android tests the decode on its own | Done | StoredPinAttemptInfoTest | SecurePreferencesTests, StoredPinAttemptInfoTests |
| Security preferences | `data/local/preferences/SecurityPreferences.kt` (EncryptedSharedPreferences `security_prefs`) | `SecurityPreferences` | Done | | SecurityPreferencesTests |
| Keychain | `AndroidKeyStore`, EncryptedSharedPreferences' `MasterKey` | `KeychainStore` (`KeychainStoring`, `KeychainError`, `KeychainAccessGroup`), `SecureEnclaveWrapper` (`KeyWrapping`) | Done | | KeychainStoreTests, KeychainRoundTripTests, SecureEnclaveWrapperTests, EntitlementsTests |
| Uninstall | `android:allowBackup="false"`: deleting the app deletes its keys and preferences | `InstallReset` (`resetIfNewInstall()`), which `NyxAppDelegate` runs before it builds the container (see Composition root, Process start) | Done; the marker `com.nyx.nyxchat.keychain-install` in Application Support says this container has been reset; with no marker it deletes `db/`, `navia/` and `vault/`, empties every Keychain service (the biometric one included) and writes the marker, in that order, so a crash part-way finishes at the next start; a vault is never deleted while a marker stands, and a marker with no vault, no database and no setup flag is left alone; a marker with no vault beside store files or a setup flag is an orphan, which is reset again, and an unreadable flag wipes nothing | | InstallResetTests |
| Backups | `data_extraction_rules.xml` and `backup_rules.xml`, which exclude every storage domain from Auto Backup and a device-to-device transfer | Each store excludes the directory it makes from backups (`isExcludedFromBackup`): the vault, the database, Navia, the attachments and `tmp/`, the exports, the picks, the directory cache, the notification prompt's marker, the app lock's record and, in the app group, the push state; the Keychain's items are `ThisDeviceOnly` and never synchronizable (see Platform differences, Backups) | Done; Android's fourth case, `full backup on API 30 and below excludes every domain and includes nothing`, is not portable: iOS has one exclusion for every version and for iCloud and computer backups alike | BackupRulesTest | BackupRulesTests |

Every item is a generic password in the app's private access group
`<AppIdentifierPrefix>com.nyx.nyxchat` (`KeychainAccessGroup.appPrivate(identifierPrefix:)`),
named in every query, never synchronized, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` but the
biometric item, which is behind an access control instead. The service names the Android store,
the account the Android key:

| Service | Account | Holds | Android |
|---|---|---|---|
| `com.nyx.nyxchat.keys` | `nyx_pin_se_key` | The Secure Enclave's encrypted representation of the PIN's P-256 key agreement key | Keystore HMAC-SHA256 key `nyx_kek_mac_key` (StrongBox where the device has one) |
| `com.nyx.nyxchat.keys` | `nyx_pin_se_key.simulator` | Simulator builds only, without a Secure Enclave: the PIN's software P-256 key | |
| `com.nyx.nyxchat.biometric` | `nyx_bio_keys` | The 64-byte key block (`dbPassphrase \|\| naviaSeed`), behind `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` with `.biometryCurrentSet`: a changed biometric set, or a removed passcode, drops it | Keystore key `nyx_bio_wrap_key` wrapping the block in the vault file |
| `com.nyx.nyxchat.biometric` | `nyx_bio_keys.simulator` | Simulator builds only: the same block as a plain item, with a `SECURITY_keys` log line, as the simulator enforces no access control | |
| `com.nyx.nyxchat.user_prefs` | `user_prefs` | The JSON object of every `user_prefs` key | EncryptedSharedPreferences `user_prefs` |
| `com.nyx.nyxchat.security_prefs` | `security_prefs` | The JSON object of every `security_prefs` key | EncryptedSharedPreferences `security_prefs` |

The PIN key is the only key the app keeps for the KEK: a Secure Enclave P-256 key that
`SecureEnclavePinKey` asks for one key agreement per guess and never reads. The data keys are in the vault file, wrapped, and in memory only
between an unlock and the close of the session, as `SecretBytes` that every path wipes
(`UnwrappedKeys.zero()`, `KeyGate.close()`). The Keychain, the vault file and the database are
all device-bound, so a copy of any of them opens nothing elsewhere.

A query made while the database is locked fails with `NyxDatabaseError.closed`, where Android's
fails with `KeyGateClosedException`: the iOS stores ask the database handle, which has no key gate
in it, and the gate's refusal (`KeyGateClosedError`) is the open's, the Navia open's and the
vault's alone. A stream made while locked has finished, and the lock ends a live one without an
error, so a collector that outlives the lock sees the stream end and resubscribes at the next
session.

Not ported:

- `OldInstallProbe` (`OldInstallProbeImpl`), `WipeMarker` (`WipeMarkerImpl`), `AppRestarter`
  (`AppRestarterImpl`) and `ClearAppDataScreen`: they detect the old-install state Android's vault
  replaced, wipe it, restart the process and ask the user to clear the app's data. Nothing is
  installed from before the vault on iOS (no migration code), so `InstallReset` deletes what a
  new install must not find, with no restart and no screen. The `GetStartDestinationUseCaseTest`
  cases of this path are listed below.
- The low-RAM cost tier of `PinKek`: the cost is 64 MiB and 3 passes on every device, read from
  the vault's header, so it stays tunable. The low half of `the cost is the shipped one, and lower
  on a low-RAM device` is `PinKekTest`'s only unported part.
- The cipher and the biometric block bytes: the biometric key block is a Keychain item, the vault
  file has no block and no cipher, and there is no `BiometricCipher` to prepare or to fail.
  - `KeyVaultFileTest`: `the biometric block survives a PIN re-wrap, since its associated data
    excludes the salt and the flags` and `the biometric block of a vault without one is all zero
    bytes`.
  - `KeyVaultTest`: `a PIN change leaves the biometric block bytes as they were` and `a cipher
    under another key does not open the biometric block`.
  - `KeyVaultCommitTest`: `any bad padding from the biometric cipher is a mismatch, not an
    unverifiable vault`.
  - `LogInViewModelTest`: `should go straight to HOME when the enrolment cipher cannot be made` and
    `should turn biometrics off and go on to HOME when the enrolment prompt is cancelled`: iOS
    enrols with no prompt of its own (the screens keep their own `BiometricsDevice.authenticate`
    prompt), so there is no cipher to prepare and no prompt to cancel. `should hand the prompt the
    cipher the vault prepared` is `should hand the vault the prompt's reason and cancel title, and
    keep the PIN pad hidden`, `should not log in on a prompt result with no cipher` is `should not
    log in, and show the PIN pad, when the prompt could not be prepared`, and the three enrolment
    cases are `should raise one enrolment after a PIN login when biometrics are on and the block
    is missing`, `should raise the enrolment once, not at every PIN` and `should turn biometrics
    off and go on to the chat list when the keys cannot be wrapped`.
- `LogInViewModelTest`: `should recover an interrupted restore after the PIN opened the session,
  before HOME` and `should recover an interrupted restore after a biometric unlock too` are ported
  under their names (see Backup, Screens and wiring). iOS adds `should not recover anything after a
  PIN that was refused`.
- The three Android device tests, which need a Keystore: `BiometricKeyWrapDeviceTest`,
  `KeyVaultTimingProbeDeviceTest` and `SessionOpenHelperDeviceTest`. Their iOS counterparts are
  the real-device checks below.
- `DatabaseEncryptionHelperTest` and the classes it stands for (`DatabaseSaltManager`,
  `CryptoManager`, `PinVerifier`, `AppInitializationRepository`, the legacy PIN record upgrade):
  the iOS code is deleted, as there is nothing live to migrate from. The passphrase is a key of
  the vault, not a derivation of a salt.
- `SessionOpenHelperTest`: its write-ahead logging case and the factory case; `SessionOpenHelperRoomTest`:
  `a DAO works after the lock and the next PIN, and the same Flow collector sees a write made
  after it`, since the stream ends at the lock (see `NyxDatabaseLockTests`).
- `GetStartDestinationUseCaseTest`: `no vault but old data wipes the device, marks it, restarts and
  opens welcome`, `a device with a vault is never wiped, whatever old data is also there`, `old
  data that is still there after the wipe and restart asks for the app data to be cleared`, `a
  finished setup still there after the wipe and restart asks for the app data to be cleared`, `a
  clean device after the wipe and restart clears the mark and opens welcome`, `a failing wipe
  opens welcome with the check failed, without a mark or a restart` and `a fresh install with no
  vault and nothing stored wipes nothing`: the use case wipes nothing on iOS; `InstallReset` runs
  at process start, before the container, and `InstallResetTests` has the cases (a vault is never
  wiped, orphan stores and a setup flag with no vault are reset again, an unreadable flag wipes
  nothing, a refused removal throws and is tried again at the next start, a fresh install with a
  marker is left alone).
- Ported under an iOS name, the assertions Android's: where Android says Keystore, array or
  exception, iOS says Keychain, buffer or error, and where it says block, the flag. `KeyGateTest`:
  `hands out copies of the keys that the caller can zero without touching the gate's`, `refuses
  while closed with an exception that names the site and nothing else`, `after close both getters
  refuse at their sites and the stored arrays are zero` and `loading again replaces and zeroes the
  keys held before`. `PinKekTest`: `a different PIN, salt, cost or Keystore key gives a different
  KEK`, `a missing KEK key is null on unlock and is never generated`, `a failing Keystore is an
  exception, never a KEK` and `every intermediate array is zeroed`. `KeyVaultTest`: `a failing
  Keystore is unverifiable` and `every array made on the way is zeroed`; its four biometric
  cases are `BiometricVaultImplTests`', under Android's names but for `deletes its key`, which is
  `deletes its item`. `KeyVaultCommitTest`: `a new vault is not committed, and commit
  marks it without the PIN and keeps both blocks opening` and `create with the keys loaded keeps
  the biometric block of the vault they came from` keep the flag. `SecurityRepositoryImplTest`:
  `should deny without counting when the KEK key is gone`, `should deny without counting when the
  Keystore fails` and `should refuse to change the PIN when the KEK key is gone`.
- `UserPreferencesInterface`, whose two methods `SecurePreferences` has; `CryptoManager.getMasterKey`'s
  `SecretKey`; and `DatabaseEncryptionHelper.createEncryptedDatabase`'s Room builder, which
  `NyxDatabase` replaces over GRDB.

Checks on a real device, which the simulator cannot make (it enforces no Keychain access control,
and its Secure Enclave is Apple's software one), and which the query-shape tests
(`KeychainBiometricKeyStoreTests`) stand in for until then:

1. A biometric unlock reads the item `nyx_bio_keys` with the context that passed the prompt, and
   opens the app with no second prompt; the first read after the app is reinstalled finds no item.
2. After a fingerprint or a face is added or removed in Settings, the next read of the item fails
   as `errSecItemNotFound` or `errSecAuthFailed`, which `KeychainBiometricKeyStore` reads as an
   invalidation: the login screen shows the PIN pad and the notice, turns biometrics off, and the
   PIN unlock and a new enrolment work.
3. An `LAContext` that has passed `evaluatePolicy` stays valid while the session lock is held by a
   close (`unlockAndStartSession` waits for a lock's close first), and is not asked for again.
4. Removing the device passcode drops the item, and the PIN unlock still opens the vault.
5. The vault file is unreadable while the device is locked (`complete`), the app is not launched
   with it in the background while locked, and a restored backup carries neither the vault nor the
   biometric item.
6. An unlock takes under two seconds on the oldest supported iPhone: the Argon2 at 64 MiB and the
   open of the six SQLCipher connections.
7. The Secure Enclave PIN key survives an app update and a restart of the device, and a vault
   copied to another device is useless.

## Security

The PIN, biometrics and the integrity checks, in `NyxSecurity/Pin`, `NyxSecurity/Biometrics` and
`NyxSecurity/Integrity` (NyxKit), with `AppLockTimeout` and the use cases in `NyxDomain/Security`.
nyx-android paths are under `app/src/main/java/com/nyx/nyxchat`. The PIN attempts are stored
through `SecurePreferences` (`PinAttemptRecord`), and the risk acknowledgement through
`SecurityPreferences`, and the PIN key in the Keychain items of the
naming table under Keys.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| PIN record | `data/crypto/KeyVault.kt`, `data/security/KekMac.kt` (the record is the vault; see Keys) | `KeyVault.unlockWithPin(_:)`, the marker `KeyVault.recordMarker` (`v3:vault`) that `PinProtector.protect(pin:)` returns | Done | KeyVaultTest, PinKekTest | KeyVaultTests, PinKekTests |
| PIN key | `data/security/PinMacKey.kt`, `AndroidKeystorePinMacKey.kt` | `PinMacKey`, `SecureEnclavePinKey` (internal) | Done | AndroidKeystorePinMacKeyTest, AndroidKeystorePinMacKeyDeviceTest (the cases with an iOS counterpart) | SecureEnclavePinKeyTests |
| PIN attempts | `data/security/PinAttemptManager.kt` | `PinAttemptManager`; `AttemptInfo`'s computed members on `PinAttemptRecord` | Done | PinAttemptManagerTest | PinAttemptManagerTests |
| Security repository | `data/repository/SecurityRepositoryImpl.kt` | `SecurityRepositoryImpl`; the PIN is checked and changed through the vault, and a vault that cannot be checked denies the unlock without counting an attempt | Done | SecurityRepositoryImplTest | SecurityRepositoryImplTests |
| Biometrics | `data/repository/BiometricsRepositoryImpl.kt` (`BiometricManager`, `BIOMETRIC_WEAK`) | `BiometricsRepositoryImpl` (LocalAuthentication) | Done; the biometric prompt is FeatureLock's | | BiometricsRepositoryImplTests |
| Jailbreak detection | `data/security/RootDetector.kt` | `JailbreakDetector` | Done | | JailbreakDetectorTests |
| App integrity | `data/security/AppIntegrityChecker.kt` | `AppIntegrityChecker` | Done; no signing-team check and no file-name heuristic (see Platform differences, Pre-launch security items) | | AppIntegrityCheckerTests |
| Security manager | `data/security/SecurityManager.kt` | `SecurityManager` | Done | | SecurityManagerTests |
| Device integrity repository | `data/repository/DeviceIntegrityRepositoryImpl.kt` | `DeviceIntegrityRepositoryImpl` | Done | DeviceIntegrityRepositoryImplTest | DeviceIntegrityRepositoryImplTests |
| App lock timeout | `domain/security/AppLockTimeout.kt` | `AppLockTimeout` (NyxDomain) | Done | AppLockTimeoutTest | AppLockTimeoutTests |
| App lock policy | `domain/security/AppLockPolicy.kt` | `AppLockPolicy` (`shouldLock`, `timeUntilLock`, `defaultTimeoutMs`; NyxDomain) | Done | AppLockPolicyTest | AppLockPolicyTests |
| Use cases | `domain/security/usecase/**`: `AcknowledgeDeviceIntegrityRiskUseCase`, `ChangePinUseCase`, `CheckDeviceIntegrityUseCase`, `GetAppLockTimeoutUseCase`, `GetBiometricAvailabilityUseCase`, `ObserveDeviceIntegrityUseCase`, `SetAppLockTimeoutUseCase`, `SetBiometricsEnabledUseCase` | The same names, structs called as functions, with nested `Params` and `Result` (`NyxDomain/Security/SecurityUseCases.swift`); the four the Settings view model takes conform to `UseCase`, `NoParamsUseCase` and `NoParamsSyncUseCase` | Done | AcknowledgeDeviceIntegrityRiskUseCaseTest, ChangePinUseCaseTest, CheckDeviceIntegrityUseCaseTest, ObserveDeviceIntegrityUseCaseTest | SecurityUseCaseTests |
| Test fakes | Mockito mocks of the three repositories | `FakeSecurityRepository`, `FakeDeviceIntegrityRepository`, `FakeBiometricsRepository` (NyxTestSupport) | Done | | |

The PIN record is the vault, as Android's: the PIN is right when its KEK opens the PIN block of
the vault file (AES-256-GCM, the authentication tag the only judge), and the stored record is
only the marker `v3:vault`. A mismatch is a CryptoKit authentication failure and nothing else; a
vault that cannot be checked (no file, a file of another format, the PIN key gone, the Keychain
or Argon2 failing) is `unverifiable`, which denies the unlock without counting an attempt and
never generates a PIN key. `SecurityRepositoryImpl.updatePin` re-wraps the same keys under the
new PIN with a fresh salt and nonce, under the lock that serialises the unlocks, and refuses
before it touches the vault when the PIN is locked out; a wrong current PIN counts toward the
same lockout. Every buffer that held the PIN, a key or a MAC input is wiped.

Not ported: `SecurityManager.getSecurityWarningMessage`, `shouldEnableHighSecurityFeatures` and
`clearSecurityData`, which nothing on Android calls (`SecurityPreferences.clearSecurityData()` is
ported); `RootDetector`'s Build Properties, Test Keys and SU Command checks and
`AppIntegrityChecker`'s Xposed and Substrate class lookups, which have no iOS counterpart (see
Platform differences); and `SecurityConfigGenerator`, which printed the APK signature. iOS has no
signing-team check, and no file-name heuristic over the bundle (see Pre-launch security items).

## Persistence

The app's encrypted database, in `NyxPersistence` (NyxKit), over GRDB on SQLCipher. nyx-android
paths are under `app/src/main/java/com/nyx/nyxchat/data/local`.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Database | `database/AppDatabase.kt` (Room, `@Database(version = 38)`, 53 entities), `di/DatabaseModule.kt` | `NyxDatabase`, a stable handle (`openForSession()`, `closeForLock()`, `close()`, `fileName`, `defaultDirectory()`, `observe(_:)`), `NyxDatabaseError`, `DatabasePassphrase`, `ObservationRegistry` | Done; the DAOs of the chat, group and feature tables below; the handle opens its pool with the key gate's passphrase at the PIN and closes it at the lock (see below) | SessionOpenHelperTest, SessionOpenHelperRoomTest, DaoFlowEndOnLockTest | CipherTests, PassphraseLifetimeTests, DatabaseLocationTests, ReaderConnectionsTests, NyxDatabaseLockTests, DaoFlowEndOnLockTests |
| Schema | `app/schemas/com.nyx.nyxchat.data.local.database.AppDatabase/38.json`, Room's export | `AppDatabaseSchema` (`statements`, `version`, `androidVersion`, `apply(to:)`) | Done; schema version 45 on iOS, Room's 38 (`room_38.json`, 53 entities; `androidVersion` is the number a backup manifest names, `version` only the iOS file's own), with the deliberate differences `SchemaParityTests` names: `call_seen` holds the call id and `seen_at`, not `call_hash` and `expires_at`; `mailboxes` has Room's columns beside three of its own (`renew_due_at`, `close_at`, `orphan_seen_at`), and keeps `wake_key` as a blob; the wallet's `pay_tokens`, `pay_pending_issue` and `pay_funded` have a shape of their own and are never in a backup, `pay_codes` is Room's, and `pay_parked` is not created; Room's `group_members.moved_to` and `group_leave_outbox.not_before` are the iOS tables `group_member_moves` and `group_leave_delay`. A backup holds Android's rows for all of these (`AndroidShape`): `mailboxes` with `wake_key` as base64url text and `state` as `PREPARING`, `ACTIVE` or `CLOSING`, and the two moves in the `moved_to` and `not_before` columns, so a backup made on either platform restores on the other, with the same tables carried and left out (`ExportScopeTests`, `AndroidArchiveTests`). `messages.remind_at`, `repeat` (NOT NULL, default `none`) and `sent_at`, `message_recipients.sent_at`, `conversations.pair_secret` and `account.wake_pad_seed` are Room's own columns. `sent_at` travels in a backup both ways as a nullable column, and an archive without it restores with NULL. A message's pin is Room's `pinned_at`, `pinned_until` and `pinned_by` columns of `messages`, kept on an update of the row, so a backup carries it both ways. The control frames' state of Room 21 is squashed in: the timer, view-once, edit and delete columns of `messages`, the timer and verification columns of `conversations`, which U25 fills without a schema change (`verified_via` and `verified_at`, kept from the first mark only; `scan_intake` and `scan_nonce`, the open camera scan that a `contact-confirm` answers), the timer of `incoming_group_invites`, and `message_reactions`, `message_pending_ops`, `message_control_outbox` and `message_tombstones`; Room 22 adds the hidden chats (`is_hidden`, `marked_unread`, `hidden_code`) and the media screen's columns of `attachments` with their index; Room 23 the scheduled send (`messages.scheduled_at` and its index); Room 24 the `account` table (the display name, the avatar and the mediator DID), which a backup does not carry as a table (`ExportScope.excludedTables`): the three travel in the settings record. `group_pending_frames`, the group chat and attachment frames held until the roster names their sender (`PendingGroupFrames`), was edited into 24 and is not carried either. Room 25 adds `chat_delete_outbox` (the `navia/1.0/chat-delete` a deleted direct chat still owes its peer; it outlives the conversation and is not carried by a backup) and the `erase` column of `group_leave_outbox`. | | SchemaParityTests, AppDatabaseSchemaTests, SchemaUseTests |
| Transactions | `database/transaction/DatabaseTransactionRunner.kt` (`DatabaseTransactionRunner`, `RoomTransactionRunner`) | `DatabaseTransactionRunner`, `GRDBTransactionRunner` | Done | | TransactionRunnerTests |
| Licences | | `DatabaseLicenses` (`Resources/Licenses`), `THIRD_PARTY_NOTICES.md` | Done | | DatabaseLicensesTests |
| Contacts | `database/dao/ContactDao.kt`, `entity/ContactEntity.kt`, `mapper/ContactMapper.kt` | `ContactStore`, `ContactRecord`, `ContactMapper` | Done | ContactDaoTest | ContactStoreTests, ContactMapperTests, RecordColumnsTests |
| Conversations | `dao/ConversationDao.kt`, `entity/ConversationEntity.kt`, `mapper/ConversationMapper.kt` | `ConversationStore`, `ConversationRecord`, `ConversationMapper` | Done | ConversationDaoTest, ConversationMapperTest | ConversationStoreTests, ConversationMapperTests, RecordColumnsTests |
| Messages and their recipients | `dao/MessageDao.kt`, `entity/MessageEntity.kt`, `entity/MessageRecipientEntity.kt` (`MessageRecipientStatus`), `entity/LinkPreviewThumbEntity.kt`, `entity/MessageWithAttachments.kt`, `mapper/MessageMapper.kt` | `MessageStore` (its chat query is `getMessagesWithAttachmentsForConversationWindow(_:limit:)`, with `positionOf`, `getMessageHoldingAttachment`, `getSearchablePage` (`SearchableMessageRow`) and `markIncomingAsRead`; see Platform differences, Chat window), `MessageRecord`, `MessageRecipientRecord`, `MessageRecipientStatus`, `LinkPreviewThumbRecord`, `MessageWithAttachments`, `AttachmentSummary`, `AttachmentWaveform`, `MessageMapper`, `RecordMappingError` | Done; `reply_to_message_id` and `reply_quote` carry a reply (the mapper reads and writes them, and `existingIds` is the query behind the quotes of originals older than the window); `link_preview` is the stored preview (url, title, description and whether it has a thumbnail), the mapper reads and writes it, and `link_preview_thumbs` holds the picture, written in the transaction of its message (`insertThumb`, `thumbOf`, `deleteThumb`; see Platform differences, Link previews) | MessageDaoTest, MessageDaoWindowTest, MessageMapperTest | MessageStoreTests, MessageStoreLinkPreviewThumbTests, MessageStoreWindowTests (`existing ids names the quoted originals that are stored in this conversation`, and the two `getSearchablePage` cases of `MessageDaoWindowTest`, with a check of the query's plan), MessageStoreReplyColumnsTests (iOS-only: no write path clears the reply or the preview), MessageMapperTests, RecordColumnsTests |
| Inbox journal | `dao/InboxJournalDao.kt`, `entity/InboxJournalEntity.kt` | `InboxJournalStore`, `InboxJournalRecord` (`PENDING`/`DONE`/`DEAD`, the attempt count, the digest key and the (sender, message id) key) | Done; replaces `processed_messages` (nothing is live, so the schema is squashed, `room_27.json`) | InboxJournalDaoTest | InboxJournalStoreTests, RecordColumnsTests |
| Ratchet accounts, sessions and peers | `dao/RatchetDao.kt`, `entity/RatchetEntities.kt` | `RatchetStore`, `RatchetAccountRecord`, `RatchetSessionRecord`, `RatchetPeerRecord` (the account and session blobs are vodozemac pickles sealed under a key the backup does not carry; the peer row holds the pinned identity key, the init rate limit and the owed hello and resend) | Done; the tables never leave the device (`ExportScope`) | | RatchetServiceTests, SchemaParityTests, ExportScopeTests |
| Pending invitations | `dao/PendingInvitationDao.kt`, `entity/PendingInvitationEntity.kt` | `PendingInvitationStore`, `PendingInvitationRecord` (key: invite id and sender DID) | Done | | PendingInvitationStoreTests, RecordColumnsTests |
| Attachments | `dao/AttachmentDao.kt`, `entity/AttachmentEntity.kt`, `entity/AttachmentPreviewEntity.kt`, `mapper/AttachmentMapper.kt` | `AttachmentStore`, `AttachmentRecord`, `AttachmentPreviewRecord`, `AttachmentMapper` | Done | AttachmentDaoTest, AttachmentMapperTest | AttachmentStoreTests, AttachmentMapperTests, RecordColumnsTests |
| Store support | Room's generated DAO code: `Flow` queries, `OnConflictStrategy`, `@Upsert`, `@Update`, list parameters | `StoreObservation` (behind `NyxDatabase.observe(_:)`), `RoomWrites` (`insertOrIgnore`, `upsertRow`, `updateRow`), `SQLListParameter`, in `Stores/Support` | Done | | StoreObservationTests, RoomWritesTests |
| Group members | `database/dao/GroupMemberDao.kt`, `database/entity/GroupMemberEntity.kt` | `GroupMemberStore`, `GroupMemberRecord` | Done | GroupMemberDaoTest | GroupMemberStoreTests, GroupAndFeaturesRecordTests |
| Group invites | `database/dao/GroupInviteDao.kt`, `database/entity/GroupInviteEntity.kt` (`GroupInviteEntity`, `IncomingGroupInviteEntity`) | `GroupInviteStore`, `GroupInviteRecord`, `IncomingGroupInviteRecord` | Done | GroupInviteDaoTest | GroupInviteStoreTests, GroupAndFeaturesRecordTests |
| Invite answer outbox | `database/dao/GroupInviteAnswerOutboxDao.kt`, `database/entity/GroupInviteAnswerOutboxEntity.kt` | `GroupInviteAnswerOutboxStore`, `GroupInviteAnswerOutboxRecord` | Done | GroupInviteAnswerOutboxDaoTest | GroupInviteAnswerOutboxStoreTests, GroupAndFeaturesRecordTests |
| Leave outbox | `database/dao/GroupLeaveOutboxDao.kt`, `database/entity/GroupLeaveOutboxEntity.kt` | `GroupLeaveOutboxStore`, `GroupLeaveOutboxRecord` | Done | GroupLeaveOutboxDaoTest | GroupLeaveOutboxStoreTests, GroupAndFeaturesRecordTests |
| Pending removals | `database/dao/GroupPendingRemovalDao.kt`, `database/entity/GroupPendingRemovalEntity.kt` | `GroupPendingRemovalStore`, `GroupPendingRemovalRecord` | Done | GroupPendingRemovalDaoTest | GroupPendingRemovalStoreTests, GroupAndFeaturesRecordTests |
| Remove outbox | `database/dao/GroupRemoveOutboxDao.kt`, `database/entity/GroupRemoveOutboxEntity.kt` | `GroupRemoveOutboxStore`, `GroupRemoveOutboxRecord` | Done | | GroupRemoveOutboxStoreTests, GroupAndFeaturesRecordTests |
| Roster outbox | `database/dao/GroupRosterOutboxDao.kt`, `database/entity/GroupRosterOutboxEntity.kt` | `GroupRosterOutboxStore`, `GroupRosterOutboxRecord` | Done | GroupRosterOutboxDaoTest | GroupRosterOutboxStoreTests, GroupAndFeaturesRecordTests |
| Ended memberships | `database/dao/EndedGroupMembershipDao.kt`, `database/entity/EndedGroupMembershipEntity.kt` | `EndedGroupMembershipStore`, `EndedGroupMembershipRecord` | Done | | EndedGroupMembershipStoreTests, GroupAndFeaturesRecordTests |
| Whistle features | `database/dao/WhistleFeaturesDao.kt`, `database/entity/WhistleFeaturesEntity.kt` | `WhistleFeaturesStore`, `WhistleFeaturesRecord` | Done | | WhistleFeaturesStoreTests, GroupAndFeaturesRecordTests |
| Group mapper | `database/mapper/GroupMapper.kt` | `GroupMapper` (`UnknownInviteStatusError`) | Done | | GroupMapperTests |

The file is Android's `nyx_encrypted.db`, with its `-wal` and `-shm`, in
`Library/Application Support/db` of the app's container (not the app group's, which the
notification service extension shares). The directory is excluded from backups, as Android's
`data_extraction_rules.xml` and `backup_rules.xml` exclude the database, and it and its files have
the file protection `completeUnlessOpen`. `NyxDatabase` is a GRDB `DatabasePool` in WAL mode with
foreign keys on, as Room turns them on; `open` opens its writer and all of its five readers, and
they stay open until it closes.

The handle owns the lifetime of the pool, as Android's `SessionOpenHelper` owns its delegate's.
`openForSession()` opens the pool with the passphrase of the key gate, and does nothing when it is
open; `closeForLock()` ends the session's use of it, in this order: the database is locked (every
access throws `NyxDatabaseError.closed`, and `observe(_:)` gives a stream that has finished), every
observation ends without an error, the transactions that are running get two seconds, on the
database's clock, to end and are then aborted (`TransactionSession.abortForLock()`, which rolls
the transaction back and makes its later `end` throw `closed` rather than wait), the pool closes
and a connection that fails to close is logged, not thrown, and the passphrase is wiped whatever an
earlier step did. The stores built over the handle outlive the lock, and a store's query while
locked fails with `NyxDatabaseError.closed`, where Android's fails with `KeyGateClosedException`.
GRDB's `ValueObservation` is named in `StoreObservation.swift` alone (`DaoFlowEndOnLockTests`),
which registers every stream with the lock, as Android exposes each DAO `Flow` through
`endOnLock()`.

`AppDatabaseSchema` is Room's schema 38 as iOS's schema version 45, with Room's own
`createSql` for each table and index, in Room's order. The first public release shipped iOS's 41
and Room's 35, and `scripts/ci-hygiene.sh schema` fails for a later version that has no migration
from it. 41 to 42 adds `group_calls.joined_at`, which Android's table had from its first release;
a call stored before it reads as not known to have been joined or not, so its row says neither
for a member's call and never "Missed call". 42 to 43 adds `contact_pictures`, the picture the
user puts on a contact, which goes with its chat. 43 to 44 adds `group_leave_outbox.successor_did`,
the member a queued leave of a group's admin names (Room 37). 44 to 45 adds `device_closings`, the
closings of a linked device's DIDs, which no backup carries, and `message_control_outbox.removal`
(Room 38).
The version is the file's `PRAGMA user_version`, where Room keeps its own. `SchemaParityTests`
reads Room's export (`room_38.json`, a byte copy pinned in `PROVENANCE.md`, so the oracle is
Android's file and not the iOS statements) and holds the statements and a new database to it: each
table, its columns (type, `NOT NULL`, default, primary key position), its `AUTOINCREMENT`, its
indices (name, uniqueness, columns, order) and its foreign keys (columns, `ON UPDATE`,
`ON DELETE`), as SQLite reports them (`sqlite_master`, `PRAGMA table_info`, `index_list`,
`index_xinfo`, `foreign_key_list`), and no table beside them but `sqlite_sequence`. A later Android
schema change replaces the statements and raises `AppDatabaseSchema.version` in the same step, with
Room's new export copied for the parity test; `SchemaParityTests` pins the digest of the statements
under each version, so a change to the statements without a new version fails there.

`NyxDatabase.open` brings the file to that version through `AppDatabaseSchema.apply(to:)`: a new
file gets the schema; a file at the current version is left as it is; an older one goes through
`AppDatabaseSchema.migrations`, each step in one transaction with its version number. Only the tables
a step names in `rebuilds` are checked for a reference to nothing after it, and a step reads no more
of the file than it needs: one damaged page must not keep the file from opening. A file no step
leads from stays as it was. A newer build's fails the open with `ChatsUnreadableError`: the login says
"This version of Nyx can't open your chats" and offers the App Store, where Android's says the same
when Room refuses the file. Any other file, one with no `user_version`, an older one with no step,
one the passphrase does not open, a damaged first page or a file cut short, fails it with
`ChatsDamagedError`: the login says "Your chats could not be read", with the text of Android's
`chats_damaged`, and the file is never deleted or made again. A page that fails its check in an
open session (`NyxDatabase.isDamage`: `SQLITE_CORRUPT` and `SQLITE_NOTADB` only, never a busy file,
a full disk or low memory) fails that query with `ChatsDamagedError` and is told once per process
(`ChatsDamagedNotice`, which the modal host shows); the readers are replaced and the session goes on
with what is intact. A message whose handlers meet it is not ACKed, gives its attempt back, is set
aside in memory for the rest of the process and runs again after the next start.
`AppDatabaseSchemaTests` and `DamagedDatabaseTests` hold each case to it on encrypted files, and
`SchemaUseTests` holds the sources to it:
`NyxDatabase` opens through `AppDatabaseSchema.apply(to:)`, and no other source names `erase()`,
`eraseDatabaseOnSchemaChange` or `dropAllDatabaseObjects`.

`GRDBTransactionRunner` keeps the semantics of `withTransaction` on SQLCipher's `SQLiteSession`:
the block runs in one `BEGIN IMMEDIATE` transaction in the caller's isolation; the reads and writes
of `NyxDatabase` it makes, or its child tasks make, run inside it; a runner called from the block
joins it; and when a nested block or a write inside it throws, the whole transaction rolls back at
its end even if the block caught the error, with the block's result returned, as `SQLiteSession`
ends a transaction whose child failed.

Each Room entity is a GRDB record (`FetchableRecord`, `PersistableRecord`, `Codable`) with the
entity's column names, and each DAO a store over `NyxDatabase` with one method per DAO method under
its name and with its SQL: the same ordering, `LIMIT`s, conflict strategy and compare-and-set row
counts. A record's property is optional exactly where its column is nullable, and its type is the
Kotlin field's (`String`, `Int64` for a `Long`, `Int` for an `Int`, `Bool`, `Data` for a
`ByteArray`); `RecordColumnsTests` holds each record to its table of the app's schema, column
by column. The enum columns stay `String` on the records, as on the entities, and the mappers read
them: `ConversationMapper` falls back to `DIRECT` and `ACTIVE` with Android's warning texts,
`AttachmentMapper` to `file`, `failed` and `none`, and `MessageMapper` throws
`RecordMappingError.unknownEnumName(column:)` where Kotlin's `valueOf` throws, naming the column
only. Enum names and the DIDs `ConversationMapper.hasParticipant(_:_:)` matches compare code unit
for code unit, as Java's `String.equals` does. A store's methods run through `NyxDatabase`, so they
join a transaction of `GRDBTransactionRunner` the caller runs in, and a list write runs in one
transaction, as Room runs each DAO method.

The participants column is written as Gson wrote it on Android
(`ConversationMapper.serializeParticipants(_:)`): `userId`, `displayName`, `avatarUrl` (left out
when nil), `role`, `joinedAt`, `isCurrentUser`, in that order, with Gson's HTML-safe string escapes.
It is read with NyxProtocol's org.json reader into Gson's field rules: a missing or `null`
`avatarUrl`, `joinedAt` or `isCurrentUser` takes Gson's default, unknown members are skipped, the
letters `a` to `f` that Android's release builds up to 1.0.2 wrote for the names are read as those
names on both, and anything Gson or the Kotlin constructor refuses (text that does not read, an
element that is not an object, a missing `userId`, `displayName` or `role`, a role this build does
not know) reads as no participants. What Gson's lenient reader takes and this one does not, or reads
otherwise: a number or a boolean where a string field is (Gson keeps its text), a quoted number for
`joinedAt` or a quoted boolean for `isCurrentUser`, a `joinedAt` beyond `Int64` or with a fraction
(Gson cuts it, this one reads no participants), and text after the closing `]`, which Gson refuses
and org.json ignores. Every column the app writes reads the same on both.

The group and feature stores are nyx-android's DAOs of those tables, one store per DAO and one
method per DAO method, with its SQL as Room has it; their records are its entities, with its
property names, and with its column names, nullability and order as their columns. Each store is a
`Sendable` struct over `NyxDatabase`: a read runs in `read` and a write in `write`, each a
transaction of its own as a Room DAO method is, or part of the `GRDBTransactionRunner` transaction
it is called in. Room's conflict strategies are kept (`RoomWrites`): an `IGNORE` insert returns the
new row id, or -1 when it wrote nothing, as Room decides it from `changes()` (`insertOrIgnore`); a
`REPLACE` insert replaces the rows it conflicts with; an `@Update` writes every column of the row
with the record's key, does nothing when there is none (`updateRow`), and fails on a unique index
(`UPDATE OR ABORT`); a `@Delete` deletes by the key; and an autogenerated key of 0
(`GroupPendingRemovalRecord.id`) is written as NULL, as Room binds it through `nullif(?, 0)`. A
method that returns a row count returns `changesCount`. A list parameter expands into one named
placeholder per element (`SQLListParameter`), as Room expands it into one `?` per element, and an
empty list matches nothing.
`GroupAndFeaturesRecordTests` holds each record to `room_38.json`, its properties to the entity's
fields and its columns to their column names, in order, and sends every column through a database
and back, stored under its affinity and NULL only in a nullable column. nyx-android has no
DAO test for the remove outbox, the ended memberships and the whistle features, and no test of
`GroupMapper`; their iOS tests are the stores' own.

`GroupMapper` is Kotlin's `GroupMapper`, function for function: `toDomainModel` throws
`GroupMapper.UnknownInviteStatusError` for a status that is no `GroupInviteStatus` name, where
`GroupInviteStatus.valueOf` throws `IllegalArgumentException`; `toIncomingEntity` stores a group
name that Kotlin's `isBlank` calls blank (`AndroidText.isBlank`) as NULL, and
`toIncomingDomainModel` reads NULL as empty text; `toMemberEntity`'s `addedAt` defaults to the wall
clock in milliseconds, as `System.currentTimeMillis()`.

Not ported: Room's `room_master_table` and its identity hash check, which the parity test stands in
for; and the test fake `InlineTransactionRunner`, which the repository streams add with their
tests. nyx-android has no migrations, `MigrationPolicy`, `MigrationTest`, `MigrationPolicyTest` or
`MigrationPolicyUseTest` since its schema was squashed, so iOS has none to port.

## Transport

The frames of the mediator WebSocket, in `NyxProtocol` (NyxCore, `Sources/NyxProtocol/Transport`):
what the app reads from the socket and the plaintexts it hands Navia to pack, byte for byte as
nyx-android reads and writes them. nyx-android paths are under `app/src/main/java/com/nyx/nyxchat`.
Besides the ported tests, each area is held to a fixture nyx-android's own code produced
(`scripts/fixtures/transport/generate.sh`, `Tests/Fixtures/PROVENANCE.md`); the generator also
writes `body_whistle_accept.json`, the organisation's accept, from a copy of the unit test's
builder that the run checks against the test source.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| JSON | Android's `org.json` (`JSONObject`, `JSONArray`, `JSONTokener`, `JSONStringer`) | `JSONObject`, `JSONArray`, `JSONTokener`, `JSONStringer`, `JSONValue`, `JSONError` (`Sources/NyxProtocol/JSON`, which the body codecs use too) | Done | | OrgJSONFixtureTests (`org_json_fixture.json`), JSONCodeUnitTests, JSONNestingTests |
| JSON depth | The `JsonText` guard of `domain/model` (nesting past 64 levels is not read, so a body of ten thousand `[` stays text and cannot overflow the stack) | `JsonText` (`Sources/NyxProtocol/JSON`), which `InboundMessageJson.parseWhole` and `ReplyToCodec` use | Done | InboundMessageJsonTest, ReplyToCodecTest (`a body nested thousands of levels deep stays plain text and does not crash`) | JsonTextTests, InboundMessageJsonTests |
| Inbound frames | `data/websocket/MediatorEnvelope.kt` | `MediatorEnvelope` (`Inbound`, which carries the frame's `receivedAt`; `Lane`, `parse`, `lane`, `ackTarget`, `ackIDs`) | Done | MediatorEnvelopeTest | MediatorEnvelopeTests, TransportFixtureTests (`mediator_envelope_fixture.json`) |
| Handler documents | `data/websocket/InboundMessageJson.kt`, `domain/model/InboundBodySize.kt`, `domain/model/InboundReceivedAt.kt` | `InboundMessageJson` (`build(receivedAt:)`, `withoutSenderProof`, which strips a claimed `received_at` too), `InboundBodySize`, `InboundReceivedAt` (`parse`, `of`, `timestampOf`), in `Sources/NyxProtocol/Transport` | Done | InboundMessageJsonTest, InboundReceivedAtTest | InboundMessageJsonTests, InboundBodySizeTests, InboundReceivedAtTests, TransportFixtureTests (`inbound_message_json_fixture.json`) |
| Direct frames | `data/websocket/control/MediatorDirectFrame.kt`, `MediatorSession.kt`, `MediatorConnection.kt`, `domain/websocket/model/MediatorFeature.kt`, `NackCode.kt` | `MediatorDirectFrame` (`Nack`, `sessionOf`, `nackOf`, `requestIDOf`), `MediatorSession`, `MediatorConnection`, `MediatorFeature`, `NackCode` | Done | MediatorDirectFrameTest | MediatorDirectFrameTests, TransportFixtureTests (`mediator_direct_frame_fixture.json`) |
| Results | `domain/websocket/model/ControlResult.kt`, `AckResult.kt` | `ControlResult` (`Reason`), `AckResult` | Done | MediatorDirectFrameTest (the reply's text) | MediatorDirectFrameTests |
| Advertise attributes | `domain/websocket/model/AdvertiseAttrs.kt`, `AdvertiseRequest.kt` (`ReceiveDidSource`), `DidClass.kt`, `WakeType.kt`; `data/navia/MediatorAuthAdvertiser.kt` `membersOf` | `AdvertiseAttrs` (`members(backgroundDeliveryOn:)`), `AdvertiseRequest`, `ReceiveDidSource`, `DidClass`, `WakeType` | Done | MediatorAuthAdvertiserAttributesTest (the frame shapes) | MediatorPlaintextTests, TransportFixtureTests (`mediator_plaintext_fixture.json`) |
| Outbound plaintexts | `data/websocket/WebSocketManager.kt` `createAuthMessage` (with its optional `device_epoch`) and `buildAck`; `MediatorAuthAdvertiser.sendTodaysFrame`; `data/websocket/control/MediatorControlClient.kt` `pack`; the auth, ACK and NACK types | `MediatorPlaintext` (`connectionAuth(deviceEpoch:)`, `ack`, `advertise`, `control`, `forwardHintMembers`, `typeAuth`, `typeAck`, `typeNack`, `typeForwardHint`) | Done; the socket manager sends the AUTH (with the install's `device_epoch` when it has one), the delivery ACKs and the liveness probe, and `MediatorAuthAdvertiser` the advertises (see Network) | MediatorControlClientTest and MediatorAuthAdvertiserAttributesTest (the frame shapes) | MediatorPlaintextTests, TransportFixtureTests (`mediator_plaintext_fixture.json`) |
| Frame budget | `domain/websocket/model/FrameTooLargeException.kt`; `WebSocketManager.checkFrameBudget` | `FrameTooLargeError`, `FrameBudget.check` | Done | FrameTooLargeExceptionTest | FrameTooLargeTests, TransportFixtureTests (`wire_limits_fixture.json`) |
| Wire limits | `data/navia/WireLimits.kt` (`withoutNul`, the rule of `domain/model/MessageText.kt`); ids from `UUID.randomUUID().toString()` | `WireLimits.withoutNul`, `WireLimits.newID()` | Done | WireLimitsTest (all but `should mint chat message ids as 36-character UUID v4 strings inside the id limits`, which needs `Message.createTextMessage`) | WireLimitsTests (with `largestWhistleFrameFitsTheCap`), TransportFixtureTests (`wire_limits_fixture.json`) |

`InboundBodySize` has no Android test class of its own: its tests are the cases of
`InboundMessageJsonTest` and of the attachment and features handler tests, with the bounds of the
Kotlin `Int` it returns.

Not ported here: what the senders do around these frames. The AUTH, the control plane, the
the socket manager (`WebSocketManager`, `AckTracker`, `UnpackAttempts`, the
liveness probe and `WebSocketLivenessMonitor`) are under Network below, and so is
`MediatorAuthAdvertiser`, with the rest of `MediatorAuthAdvertiserAttributesTest`.

## Navia

Navia's instance and its encrypted Askar store, in `NyxNavia` (NyxKit), over the bindings of
`Packages/NaviaBindings`. nyx-android paths are under `app/src/main/java/com/nyx/nyxchat`.
`NaviaManager` is the one owner of the instance; the domain reaches it through
`NaviaRepositoryImpl` and `MediatorDidRepositoryImpl`, the socket manager calls it directly
through its ports (see Network), as on Android, and the socket's handlers will.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Manager | `data/navia/NaviaManager.kt` | `NaviaManager`: `initialize`, `isInitialized`, `close`, the lazy `generateDid`, `packRouted` (a peer frame, to the own mediator, as a `RoutedFrame`: the frame and the id the mediator ACKs or NACKs it by), `packDirect` (a frame of the mediator's own), `unpackMessage`, `insert`, `get`, `update`, `remove`, `insertBatch`, `getBatch`, `exportEntries`, `importEntries` (Navia 2.0.0's raw entries, for the backup archive), and the `IfOpen` `packRoutedIfOpen`, `packDirectIfOpen`, `unpackMessageIfOpen` (a sender Navia cannot prove, or a message past its `expires_time` or before its `created_time`, is an error, never a message), `getIfOpen` (the store probe), `insertIfOpen`, `updateIfOpen`, `removeIfOpen`, `removeDidKeysIfOpen` | Done | NaviaManagerTest (all but `close still swallows a failing destroy and resets the state` and `a destroy that fails during cleanup never replaces the open failure`; see Navia release below); the NaviaManager part of KeyGateUseTest | NaviaManagerTests, NaviaManagerBindingTests, NaviaKeyGateUseTests |
| Errors | `data/navia/NaviaClosedException.kt`; the `RuntimeException` of a failed initialise | `NaviaClosedError` (`Navia is closed`), `NaviaInitializationError` (`Failed to initialize Navia: <type>`: the failure's type, no text and no cause, as `04652f8`..`20a8474` leave Android's, see Platform differences, Error text) | Done | | NaviaManagerTests, NaviaManagerErrorReadingTests |
| Instance | `uniffi.navia_core.DidComInterface`, mocked by construction in the tests | `NaviaBinding` over the bindings' `DidComInterface`, behind the module's `NaviaInterface`, which the tests fake (`FakeNavia`) | Done | | NaviaManagerTests, NaviaManagerBindingTests |
| Store | `File(context.filesDir, "navia.db")` | `NaviaStorage`: `Library/Application Support/navia/navia.db`, the directory and the store's files `completeUntilFirstUserAuthentication`, the directory excluded from backups | Done | | NaviaStorageTests, NaviaManagerBindingTests |
| Repository | `data/repository/NaviaRepositoryImpl.kt` (`mapNaviaError`) | `NaviaRepositoryImpl` | Done | NaviaRepositoryImplTest (`a CancellationException from the manager propagates out of every operation` as `a cancelled caller gets each operation's error with the CancellationError as its cause`) | NaviaRepositoryImplTests |
| Ratchet | `data/ratchet/RatchetCrypto.kt`, `RatchetSealer.kt`, `NaviaManager.packRouted` and `packRoutedIfOpen` (the seal), `NaviaManager.packSelfProbeIfOpen`, `RatchetPacking` | `RatchetCrypto`, `NaviaRatchetCrypto` (Navia's `RatchetEngine`: blobs in, blobs out), `SessionRatchetCryptoProvider` (the pickle key is an HMAC-SHA256 of the database passphrase, label `nyx/ratchet/pickle-key/v1`), `RatchetPacking` (NyxNavia's port, implemented by `RatchetSealer` in NyxData), `NaviaManager`'s seal at the pack choke point: every peer frame but the bare send types (`init`, whistle `open`) leaves as `navia-ratchet/1.0/msg`, a pair with no session throws `RatchetNoSessionError` and reaches Navia not at all; `packSelfProbeIfOpen` packs a trust-ping only, bare, and throws `SelfProbeTypeError` for any other type | Done; iOS has no trust-ping self probe (its release probe is a redial), so the probe method has a test and no caller | NaviaManagerTest (the sealing cases) | NaviaManagerRatchetTests, RatchetVectorsTests (`ratchet-v3.json`, navia's known answers with each step's `epoch`, replayed through `NaviaRatchetCrypto`, with the bundle's `kh`), RatchetSealerTests |
| Mediator DID | `data/repository/MediatorDidRepositoryImpl.kt` (`my_did_for_mediator` of `UserPreferences`) | `MediatorDidRepositoryImpl`, over the read of the account's mediator DID (`AccountStore`) the composition root hands in | Done; built by NyxAppCore's `AppContainer` (`mediatorDidRepository`) (see Composition root), over the session's `AccountStore` | MediatorDidRepositoryImplTest | AccountStoreTests, UserRepositoryImplTests |

`NaviaManagerBindingTests` run the manager over the real bindings, with stores in temporary
directories: a pack in one store unpacks in another, a store reopens with its seed and refuses
another, a missing entry reads as empty text and its removal is a `DatabaseError` saying `not
found` (which `removeDidKeysIfOpen` and `getSecureData` rely on), and the keys `generateDid`
stores go with `removeDidKeysIfOpen`.

Not ported: `NaviaManager.Categories`, which nothing reads; the `UnsatisfiedLinkError` branch of
`initialize`, as the framework links at build time; Navia's `packNoForward`, which Android's
`NaviaManager` has no member for and only the call code names. `MediatorAuthAdvertiser`, which
Android keeps in `data/navia`, is under Network, and `MediatorRoutingRepositoryImpl` under Data. The
rest of `KeyGateUseTest`,
which scans the session, the other key sites and the socket together, is `KeyGateUseTests`, and
the `NaviaManager` cases of `KeyFreeProcessStartTest` and `KeyFreeEntryPointsImportsTest` are
`KeyFreeProcessStartTests` and `KeyFreeEntryPointsImportsTests`, with the composition root (see
Composition root).

## Tor

The Tor transport of anonymous whistles (T11 and its T14 fixes on Android, T15 on
iOS), in `NyxTor` (NyxKit) over navia-tor and go-pt, with the parts that need no Tor in `NyxOnion`
(NyxCore), which tests on macOS. nyx-android paths are under
`app/src/main/java/com/nyx/nyxchat/data/tor`. Only the whistle path, the Tor screen and "Use Tor for all chats" (T21, below) start Tor in this port (T16, see
Whistle links below, and T18 below): the app container makes the controller
(`AppContainer.torController`, which touches no file and makes no native call) and `WhistleLinks`
and `TorRepositoryImpl` ask it to start. `TorWiringTests`
fails when a source other than the container names the controller.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Controller | `TorController.kt`: `start(bridges)`, `stop`, `wipe`, `setDormant`, `openPort`, `closePort`, `isCurrent`, one `Mutex` for the three lifecycle calls, `StateFlow<TorStatus>` | `TorController`, an actor over the same lock (`AsyncLock`): `start(bridges:)`, `stop`, `wipe`, `setDormant(_:)`, `openPort(isolationKey:)`, `closePort`, `isCurrent`, `status` and `statusUpdates()` (an `AsyncStream`, newest value, no repeats); `TorController.live(applicationSupport:onionHosts:)`. A route that had been `ready` is judged blocked only after windows four times as long (`TorRouteWatch.afterReadyPatience`), and that verdict teaches `TorRoutePolicy` nothing | Done | TorControllerTest | TorRouteWatchTests, TorControllerTests (the foreground check cases: a failed transport and a dead port restart the session), PortProbeTests |
| Status | `TorStatus.kt` (`Off`, `Bootstrapping(pct)`, `Ready`, `Failed(code)`) | `TorStatus` (`off`, `bootstrapping(percent:)`, `ready`, `failed(code:)`); `TorStatusHub`, the ordered, lock-based source of the stream, drops what a stopped or older session reports | Done | TorControllerTest | TorControllerTests, UniffiTorEngineTests (`statusMapping`) |
| Engine | `TorEngine.kt`, `UniffiTorEngine.kt` (`TorEngineException(code)`) | `TorEngine` (internal), `UniffiTorEngine` over `NaviaTor`: `TorError` as a snake case code in an exhaustive switch (the library's text is dropped), `stalled(reason)` as `failed(code:)`, the manager made on the first call that needs it | Done | TorControllerTest (`FakeTorEngine`) | UniffiTorEngineTests (the real library, no network), TorFakes |
| Bridges | `TorBridges.kt` (`TorBridgeSetting`, `Webtunnel.parse`, `TorBridgePlan`) | `TorBridgeSetting`, `Webtunnel.parse` (byte-level lines as Kotlin's `lineSequence()`, printable ASCII, 32 lines, 4096 characters, host:port, one RSA and at most one Ed25519 identity, `k=v` settings), `TorBridgePlan` | Done | TorBridgesTest | TorBridgesTests |
| Transports | `BridgeTransports.kt` (`BridgeTransportException(code)`) | `BridgeTransports`, `NaviaPTBridgeTransports` over `NaviaptStartSnowflake`, `NaviaptStartWebtunnel`, `NaviaptStopAll` and `NaviaptLastError`, on a serial queue of its own (the calls block); a last error that is not a short `[a-z_]` token is `pt_start_failed` | Done | TorControllerTest (`FakeBridgeTransports`) | BridgeTransportsTests (a real loopback webtunnel start and stop), TorControllerTests |
| Directories | `TorDirectories` in `TorController.kt`: `filesDir/tor/{state,cache}` | `TorDirectories`: `Application Support/tor/{state,cache}`, every directory and file `completeUntilFirstUserAuthentication`, the root excluded from backups, protection applied again after the client runs and after it stops | Done; see Platform differences | TorControllerTest | TorDirectoriesTests, TorControllerTests (`RecordingFileManager`) |
| Dormant | `TorController.setDormant` | `TorController.setDormant(_:)`: the flag is kept, applied to a running client at once and to a client that starts later after it starts | Done | TorControllerTest (`dormant` cases) | TorControllerTests (`dormant` cases, `startedDormantThenWoken`, `dormantWhileStarting`, `wakeWhileStarting`) |
| Ports | `TorController.openPort`, `nativeIsolationKey` (hex SHA-256) | `TorController.openPort(isolationKey:)`, `nativeIsolationKey`, `TorPort` (number and the session it belongs to), `TorPorts` (`openPort`, `closePort`, `isCurrent`) | Done | TorControllerTest (port cases) | TorControllerTests (port cases) |
| HTTP | `TorHttp.kt`: an `OkHttpClient` per isolation key, a SOCKS `Proxy` on `127.0.0.1`, a `Dns` that throws, an interceptor that applies the dial policy, no redirects | `TorHttp`, `TorSession`: a `URLSession` per isolation key over `ProxyConfiguration(socksv5Proxy:)` on `127.0.0.1` with `allowFailover` false, `OnionDialPolicy` applied to every request and WebSocket before a task exists, `RedirectRefusal`, `User-Agent: nyx` and `Accept-Language: en`, no cookies, cache or credentials; `release(_:)` | Done; see Platform differences | TorHttpTest | TorHttpTests (a real SOCKS5 listener, `FakeSocksServer`, and a loopback origin) |
| Onion hosts | `OnionHosts.kt`, `Sha3256.kt`; `BuildConfig.MEDIATOR_ONION_HOSTS` | `OnionHosts` (parse, `from(info:)`, `isOnionName`), `Sha3256` (CryptoKit has SHA-3 from iOS 26 only); the list is `NyxMediatorOnionHosts` of `Info.plist`, from `MEDIATOR_ONION_HOSTS` of `Config/Mediator.xcconfig` | Done | OnionHostsTest, TorModuleTest | OnionHostsTests, Sha3256Tests, TorWiringTests (`infoPlist`) |
| Dial policy | `OnionDialPolicy` in `TorHttp.kt` | `OnionDialPolicy.refusal(for:hosts:)`: `http` or `ws`, port 80, a baked host; the reason names no host | Done | TorHttpTest | OnionDialPolicyTests, TorHttpTests |
| No onion name to the resolver | `NoOnionDns` on the shared and link-preview clients; `Dns` of `TorHttp` | `OnionNameRefusal`, a `URLProtocol` listed first in the pinned session's configuration (`NetworkConfig`) and the blob session's (`BlobHttpClientFactory`), and `GuardedDns` of the link preview refusing the name before its delegate | Done; see Platform differences | OnionDnsRatchetTest (`app/src/test/java/com/nyx/nyxchat/data/network`), GuardedDnsTest | OnionNameRefusalTests, OnionNameRefusalWiringTests, GuardedDnsTests (`refusesOnionNames`), BlobHttpClientTests (`refusesOnionNames`) |
| ATS | `src/main/netsec/network_security_config.template.xml`, filled in by `generateNetworkSecurityConfig`: cleartext for exactly the onion hosts of the build | `scripts/tor/onion_hosts.py`, run by the "Onion hosts: ATS exceptions" build phase of the app: `NSExceptionDomains` for exactly the hosts of the build, no arbitrary loads | Done; see Platform differences | OnionNetworkSecurityConfigTest | `scripts/tor/test_onion_hosts.py`, TorWiringTests (`infoPlist`, `buildPhase`, `noArbitraryLoads`) |
| Linking | the navia AAR with `libnavia_tor.so` and go-pt's `.so`, loaded on first use | `NyxTor` links `NaviaTor` and `NaviaPT` with `.linkedLibrary("resolv")`; Xcode embeds and signs `navia_torFFI.framework` and `NaviaPT.framework` in the app | Done; see Platform differences | | `NaviaTorPTSmokeTests` (NaviaBindings), UniffiTorEngineTests, BridgeTransportsTests, NaviaInstallTests (the framework plists) |
| Licences | `go-pt/LICENSES.md` in the app's licence screen | `NyxTor/Resources/Licenses`: `GoPT-LICENSES.md` and the texts of its modules, in `THIRD_PARTY_NOTICES.md` | Done | | TorLicensesTests |
| Holds | `TorController.hold(TorHold)` and `release`: `TorHold {WHISTLES, DIRECTORY, SETTINGS}`, a client that runs while any hold is set | `TorController.hold(_:)` and `release(_:)` over `TorHold {whistles, directory, settings, main, ring}`; `stop()` and `wipe()` clear every hold | Done for `whistles`, `settings` (the Tor screen, see below) and `main` ("Use Tor for all chats", see below); `directory` is held by `TorDirectoryTransport`; every caller passes its hold to `start(bridges:hold:)`, which takes it under the lifecycle lock, so a `stop` or `wipe` between the two cannot leave a client with no holder | TorControllerTest (hold cases) | TorControllerTests (hold cases) |
| SOCKS login | navia 2.4.0: RFC 1929 login, the username is the isolation key and the password is the session's secret | `TorPorts.socksLogin(_:)` reads `proxySecret()` fresh for each connection and hands it to the proxy configuration of one session; `TorSocksLogin` prints and reflects nothing | Done | TorHttpTest | TorHttpTests (login per key, secret never in a description or a log), UniffiTorEngineTests |
| Proof of work | `PowSolver.kt` over `navia_tor.powSolve` | `PowSolver` (protocol) and `UniffiPowSolver` over `NaviaTor.powSolve`; cancelling the caller stops the search | Done | | UniffiTorEngineTests, WhistleLinksTests (scripted solver) |

Settings, Advanced, Tor (T14 on Android, T18 on iOS):

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Bridge store | `TorBridgeStore.kt`: `tor_bridge_mode` and `tor_bridge_lines` in the encrypted preferences, lines kept only for webtunnel | `TorBridgeStore` (NyxTor) over `AutoDownloadPreferences`, one `tor_bridge` entry (the webtunnel lines) so a write cannot be half done; an entry or a preferences file that cannot be read throws, so a start never reads it as the default choice. The route memory (`TorBridgeMemory`, the time direct was last blocked) lives in the wake file, readable before the first unlock | Done | TorBridgeStoreTest | TorBridgeStoreTests |
| Domain | `domain/tor`: `TorState`, `TorFailure`, `TorBridgeConfig`, `TorRepository`, six use cases | `NyxDomain/Tor`: the same types, `TorBridgeConfig` (the webtunnel lines) prints a line count and never a line; `TorRouteState`; `bridges()` throws (`UnreadableTorBridgesError` for saved lines this build cannot read, which the screen treats as unreachable and answers with Use Snowflake instead) and `applyBridges(_:)` saves and hands the choice to the running client | Done | TorUseCasesTest | TorUseCasesTests (over `FakeTorRepository`) |
| Repository | `TorRepositoryImpl.kt` | `TorRepositoryImpl` over `TorController` and the store: the status in the words of the screen, a pasted line checked with `Webtunnel.parse`, `start()` wakes the client, holds `settings` and starts with the saved bridges, `release()` ends that hold, `reset()` wipes | Done | TorRepositoryImplTest | TorRepositoryImplTests (the real controller on a scripted engine) |
| Whistle links | `WhistleLinks` starts Tor with `TorBridgeStore` | `WhistleLinks` takes a throwing `bridges` closure, `AppContainer.torBridges` over the store, read for each start (every starter of Tor takes that one closure); a choice that cannot be read starts no Tor and logs its type | Done | WhistleLinksTest | WhistleLinksTests (`startsWithTheChosenBridges`, `unreadableChoiceStartsNothing`), TorWiringTests (`startersTakeTheContainersChoice`) |
| View model | `TorSettingsViewModel.kt`: the saved choice, Tor started on open only with a bridge saved or Tor running, Apply and Reset in the application scope, one `Mutex` for the Tor calls, the release last | `TorSettingsViewModel` (FeatureSettings): the "Always use a bridge" switch applies itself and Apply shows only for a changed draft, with "Use Snowflake instead" when saved bridges cannot be reached; `onAppear()` does what `init` does, once; the Tor calls run in unstructured tasks behind an `AsyncLock`, so they end though the screen is left; `onCleared()` queues the release | Done | TorSettingsViewModelTest | TorSettingsViewModelTests |
| Screen | `TorSettingsScreen.kt` | `TorSettingsScreen`: status with the route, the bridge that runs, the always-bridge switch, the field for webtunnel lines (no autocorrection, no keyboards of other apps), Apply, Reset behind a sheet; the frame is `BackupScaffold` | Done | TorSettingsScreenTest | TorSettingsScreenTests |
| Entry | `SettingsScreen.kt`: Advanced > Tor, `Destinations.TOR_SETTINGS` | `SettingsScreen(onTor:)`, `Destinations.torSettings`, `ScreenNavigation.torSettings`; the route is a post-onboarding one | Done | SettingsAdvancedEntryTest | SettingsScreenTests (`advancedRowOpensTor`), NavigationTests |
| Strings | `strings_tor.xml` in 11 locales | the 41 keys of `tor_*` and `settings_advanced_*` in `Localizable.xcstrings` (the T21 keys are in the next section) | Done | | CatalogCompletenessTests, TorStringsTests |

Not ported here: the failure branches of Android's reset and release (iOS's `reset()` and
`release()` cannot fail, so there is no "Tor was not reset" notice and no logged release failure),
which leaves three `TorSettingsViewModelTest` cases without a counterpart (`a release that fails is
logged and nothing else happens`, `a reset that fails says so`, `cancelling the screen's scope alone
releases nothing, only leaving it does`: a view model has no scope of its own to cancel apart from
`clear()`).

## Tor for all chats

"Use Tor for all chats" (T21 on Android, `9985084b` and the `start(bridges, hold)` of `7afb3aca`): the
main account's WebSocket, blobs, link previews and push registration go over Tor to the mediator's
onion listener, with no clearnet fallback. nyx-android paths are under
`app/src/main/java/com/nyx/nyxchat/data`. The route store, the gate and the dialer seams are in
`NyxNetwork`, which never imports `NyxTor`; `NyxWhistle/MainRoute` joins the two.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Choice | `tor/MediatorRouteStore.kt`: `tor_for_all` and `main_onion_established` in the encrypted preferences, an unreadable value reads as on | `MediatorRouteStore` (`NyxNetwork`), read once, an unreadable value or text reads as on for the process; turning off takes effect only once written, an unwritten turning on is written again by the next accepted onion AUTH; the device wipe resets it | Done | MediatorRouteStoreTest | MediatorRouteStoreTests, BackupReminderTapTests (`wipeResetsTheRoute`) |
| Gate | `network/security/ClearnetGate.kt` at every clearnet session | `ClearnetGate` at `PinnedSession.connect`, the health probe, `BlobSession.start` and the link-preview transport; `MainRouteWiringTests` lists every `URLSession` builder and fails on one that is neither gated nor Tor | Done | ClearnetGateTest, PinnedHostGuardTest, MediatorHealthProbeTest, MainRouteIsolationTest | ClearnetGateTests, MainRouteWiringTests, PinnedSessionTests, MediatorHealthProbeTests |
| Socket | `websocket/MediatorSocketDialer.kt`, `WebSocketManager` redial on a route change, own isolation key | `MediatorSocketDialer`, `RoutedMediatorDialer`, `OnionMediatorDialer` (host `attempt % n`), `WebSocketManager.onRouteChanged()`; a dial that is cancelled before the socket is up takes no hold. A dial that only waited for Tor throws `MediatorRouteNotReady`: asked again after 1 s, no step of the backoff. A Tor that cannot be started is a failed try and backs off | Done | MediatorSocketDialerTest, WebSocketManagerOnionRouteTest | RoutedMediatorDialerTests, OnionMediatorDialerTests, WebSocketManagerOnionRouteTests |
| Hold and wait | `tor/MainOnionRoute.kt`, `TorHold.MAIN` balanced on every path | `MainOnionRoute` (`NyxTor`), `TorHold.main`; the app-lock deadline is taken after the Tor wait, not 30 s before the dial. After two socket sessions with no authentication the socket's port is given back, so the next dial takes a new circuit | Done | MainOnionRouteTest, TorControllerTest | MainOnionRouteTests, TorControllerTests |
| Answered ring | `tor/RingTorWarmup.kt`, `TorHold.RING` from the tap on Answer until the call is read or the ring is over; the wait for AUTH is 30 s over Tor | `RingTorWarmup` (`NyxTor`), `TorHold.ring`, asked for by `CallMachine.wantsRoute`; the level is readable only on an unlocked phone, so a process that has not read it yet starts Tor as the phone is unlocked, still before the PIN; same 30 s | Done | RingTorWarmupTest, CallManagerPushRingTest | TorControllerTests (ring cases), CallControllerTests, CallMachineTests |
| Proof of work | `account:"main"` and `pow` in the onion AUTH, cheap once established, `pow_required` redials once | `MediatorPlaintext.connectionAuth(onionProof:)`, `PowSolver` moved to `NyxOnion`, solver capped at `AppConstants.Whistle.powMaxBits` with a 90 s deadline | Done | WebSocketManagerOnionRouteTest | MediatorPlaintextTests, WebSocketManagerOnionRouteTests |
| Controller | `tor/MediatorRouteController.kt`: on stores, stops clearnet transfers and moves the socket; off stores first | `MediatorRouteController`, `MediatorRouteRepositoryImpl`; the controller is the only caller of `setTorForAll` (`MainRouteWiringTests`) | Done | MediatorRouteControllerTest | MediatorRouteControllerTests, MainRouteWiringTests |
| Blobs | `transfer/RoutedBlobTransfers.kt` | `RoutedBlobTransfers` chooses `TorBlobTransfers` or the clearnet lane for each call; clearnet requests in flight end when the route turns on (`BlobHttpClient.cancelInFlight`) | Done | RoutedBlobTransfersTest, BlobHttpClientTest, ItemUploaderTest, ItemDownloaderTest | RoutedBlobTransfersTests, BlobHttpClientTests (`closedWhileTor`) |
| Link previews | `linkpreview/RoutedLinkPreviewSource.kt` | `RoutedLinkPreviewSource` returns nothing while on, `GatedLinkTransport` ends a fetch in flight at its next request | Done | RoutedLinkPreviewSourceTest, LinkPreviewFetcherTest | RoutedLinkPreviewSourceTests, LinkPreviewFetcherTests |
| Directory and push | the directory over Tor, the push registration re-synced once a day while the socket holds | the directory already goes over Tor on iOS; the push registration goes over the main socket, so it follows the route, and `WebSocketInitializer` syncs it again once a day while the socket holds | Done | WebSocketInitializerPushRegistrationTest | WebSocketInitializerPushRegistrationTests (`syncsDaily`) |
| Notice | `ObserveMainTorNoticeUseCase` and the connection strip: nothing for the first 20 s of waiting (30 s on the first connect of a session), then connecting, and stalled at 90 s; waiting grows while dialling, is paid back while connected, stands still in the background and offline, and a lock forgets it | `ObserveMainTorNoticeUseCase` over `MainTorWait` (`NyxDomain/Tor`), worded by `ConnectionStrip` of `AppBannerViewModel`; `.quiet` hides the strip, and the stalled strip opens the Tor settings | Done | ObserveMainTorNoticeUseCaseTest, ObserveConnectionIndicatorUseCaseTest | ObserveMainTorNoticeUseCaseTests (`MainTorWaitTests` too), BannerTests |
| Offer of Standard | `ObserveStandardOfferUseCase` (3 minutes of waiting once a full round of routes has failed, 5 otherwise, counted apart from the strip's), `StandardOfferSheet`, `SwitchToStandardUseCase` | `ObserveStandardOfferUseCase` with `OfferWait`, `StandardOfferSheet` of `NyxAppCore` over the root view (not over onboarding, a lock or a blocking gate), `SwitchToStandardUseCase`; no database, one Keychain key `privacy_level_return`, written with the level in one edit; a parked session keeps the wait and only a lock starts it over; no sheet while a call screen, the security warning, the IP question of a ring or an inactive app covers it, and it takes no touch for the first second each time it comes to the front, after a system sheet or picker too; only Tor not being connected is waited on (a silent server is the strip's to say), and a network Tor finds none in is not, so a sign-in portal offers nothing; after the second Keep waiting in a process nothing more is offered; the level the tap was offered at is compared in turn with the other changes; the way back keeps the level's name alone; nothing switches without a tap | Done | ObserveStandardOfferUseCaseTest, StandardReturnTest | ObserveStandardOfferUseCaseTests (`OfferWaitTests` too), StandardReturnTests, StandardOfferViewTests |
| Way back from Standard | `ObserveStandardReturnUseCase`, `StandardReturnRow` above the chat list, `ReturnFromStandardUseCase` | the same names; the row is in `ChatsScreen`, hidden while selecting and searching; only for a person who left through the offer; the day is counted from when the list drew the row | Done | StandardReturnTest | StandardReturnTests, StandardReturnRowTests, StandardSwitchWriteTests |
| Settings | `TorSettingsScreen.kt`: the switch in the privacy section, sheets with the notifications option | `TorSettingsScreen` privacy section, hidden when the build has no onion host; the enable sheet has three actions, the disable confirmation two; a change that is not stored is said in red | Done | TorSettingsViewModelTest, TorSettingsScreenTest | TorSettingsViewModelTests, TorSettingsScreenTests, SettingsScreenTests |
| Strings | 21 keys in `strings_tor.xml` in 11 locales, three texts reworded | the same keys in `Localizable.xcstrings` (`tor_for_all_enable_notifications` says Apple, in `ios_overrides.json`); `tor_for_all_enable_files`, "Files are sent only while Nyx is open.", is iOS only (`ios_additions.json`) | Done | | CatalogCompletenessTests |

Differences that come from iOS: the dial loop and the main transfers run only in the foreground and
Tor sleeps in the background, so the main hold has no dormancy exception; the push token of
UnifiedPush is not ported (Android only).

## Whistle links

The whistle's own connection to the mediator's onion service (T12 and its T14 hold
fixes on Android, T16 on iOS): one `WhistleLink` per whistle account in `NyxWhistle` (NyxKit),
owned by `WhistleLinks`, which is `WhistleWire` for the data layer, `WhistleTransport` for the
screens and `WhistleSession` for the app's session. `NyxWhistle` is a target of its own, so the
notification and share extensions never link Arti. nyx-android paths are under
`app/src/main/java/com/nyx/nyxchat/data/whistle` and `data/websocket`.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Link | `WhistleLink.kt`, `WhistleLinks.kt` | `WhistleLink`, `WhistleLinks`: `idle`, `waitingForTor`, `connecting`, `authenticated`, `draining`; hello with a proof of work, AUTH, ACK, 10 s idle close, redial from 2 s to 60 s | Done | WhistleLinksTest | WhistleLinksTests |
| Isolation | one OkHttp client and one SOCKS login per whistle DID | `TorWhistleSocketFactory`: `TorHttp.session(for: whistleDid)`, so a port and a circuit of its own per whistle DID | Done | WhistleLinksTest | TorWhistleSocketFactoryTests, WhistleLinksTests (`oneLinkPerWhistleDid`) |
| No clearnet fallback | the factory throws when Tor is not ready | the factory throws `TorNotRunningError` or `WhistleNoOnionHostError`; a link with a reason and no Tor waits in `waitingForTor` and dials, resolves and packs nothing | Done | WhistleLinksTest | TorWhistleSocketFactoryTests, WhistleLinksTests (`waitsForTorAndDialsNothing`) |
| Waiting for Tor | `WAITING_FOR_TOR`, the banner of the chat | `WhistleLinkState.waitingForTor(since:)`, `ChatStatusBanner` with `whistles_waiting_for_tor_banner` in the 13 languages; the rows stay `SENDING`. The wait is dated on the monotonic clock, so a change of the date cannot move it | Done | | WhistleLinksTests (`waitIsDatedMonotonically`), WhistleRepositoryImplTests, MessageRepositoryImplWhistleTests, ChatViewModelWhistleLinkTests (pin and unpin, the banner follows the link) |
| Stalled wait | `WhistleNotice.WaitingForTor(stalled)` after `WAITING_FOR_TOR_STALLED_MS` (3 min) from `WhistleThreadLinkUseCase`; the banner's "Connection settings" action opens `TOR_SETTINGS` | `ChatViewModel` times it on its clock from the link's `since` (`AppConstants.Whistle.torStalledAfter`, `ChatUiState.isWhistleTorStalled`), `ChatStatusBannerContent.whistleTorStalled` carries the action (`ChatStatusBannerAction`, `ChatEvent.openTorSettings`); a closed whistle shows its closed banner and no action | Done. **Difference:** Android's busy notice has no iOS counterpart yet, so nothing here ranks against it | WhistleThreadLinkUseCaseTest | ChatViewModelWhistleLinkTests (`waitTurnsStalled`, `longWaitIsStalledAtOnce`, `endedWaitNeverStalls`, `newWaitStartsAgain`, `bannerActionOpensTheSettings`), NavigationTests (`torSettingsScreen`) |
| Opens | local first: the row, the pending record and the first message are stored, the link is woken, the open leaves when it is up; it keeps its `openId` until `open_confirmed` | `WhistleRepositoryImpl.openWhistle`, `onLinkUp(whistleDid:)` | Done | WhistleRepositoryImplTest | WhistleRepositoryImplTests |
| Closes | waits for the link, a bounded time | `WhistleWire.awaitUp(_:timeout:)` on the injectable clock, `AppConstants.Whistle.closeWaitForLink` | Done | WhistleRepositoryImplTest | WhistleRepositoryImplTests, WhistleLinksTests (`awaitUp`) |
| Typed wall | the main pack refuses a whistle DID; a whistle frame is a `WhistlePacked` | `NaviaManager.packWhistle*` return `WhistlePacked`, written only through `write(using:)`; the main packs refuse a whistle DID; sends, receipts, ratchet init, hello, features and control frames of a whistle go through `WhistleWire` | Done | | NaviaManagerWhistleTests, MessageRepositoryImpl whistle tests, WhistleLinksTests (`refusesAFrameOfAnotherAccount`) |
| Inbound wall | a delivery for a whistle DID on the main socket, or for another DID on a link, is settled like an unpackable frame; a link's frames stay out of the main connection's clock | `WebSocketManager.crossesSockets(origin:to:)` and `settleCrossSocket` (a link's `to` must be exactly its own DID, the main socket's `to` names no whistle DID by `MediatorSocketNavia.whistleVerdictIfOpen`; a closed Navia leaves the frame unsettled), `min(receivedAt, now)` for a link's `received_at` | Done | WebSocketManagerInboundPipelineTest | WebSocketManagerInboundPipelineTests (`+Whistle`) |
| Control plane on a link | `WhistleLink.request` and `WhistleLinks.request` (the `blob-*` frames of a whistle account on its own socket); the link keeps demand when a request loses its socket | `WhistleControl` (NyxDomain) over `WhistleLinks.request(whistleDid:type:requires:members:timeout:)` and `authentications()`: one frame from the whistle DID on the account's authenticated link, its answer read off the same socket and tagged with the socket's connection id; nothing is written when the link is not up or its session lacks the feature, and the link is woken | Done | WhistleLinksTest | WhistleControlTests, WhistleLinksTests |
| Blob grants of a whistle | `control/WhistleBlobControl.kt`, `control/BlobGrantCodec.kt` | `WhistleBlobControl`, `BlobGrantCodec` and `BlobFeatureJudge` (`NyxAttachments/Control`; `BlobControl` is refactored over the same codec): the requests carry `target`, the opener DID while the whistle is pending and the thread DID after the accept, read at each request; the two-connection `blob/1` rule is the account's own; a closed or deleted whistle asks nothing of the link | Done | WhistleBlobControlTest | WhistleBlobControlTests |
| Blob bytes over Tor | `transfer/TorBlobTransfers.kt` | `TorBlobTransfers`, `OnionBlobUrls`, `OnionHostIndex`, `Places` (`NyxWhistle`), through `BlobHttpClient(sender:urls:)` and `TorBlobSender` (`TorSession.bytes(for:)`): each call builds its own sender on the whistle DID's isolation key, at most two in flight for an account, foreground only, only while the whistle is open, onion hosts in order, a Tor that does not run is a network failure and no other route is tried | Done | TorBlobTransfersTest | TorBlobTransfersTests, PlacesTests |
| Lanes of whistle accounts | `transfer/WhistleBlobLanes.kt` (`TorWhistleBlobLanes`), `WhistleThreads` | `WhistleBlobLanes` and `BlobLane` (`NyxAttachments`), `TorWhistleBlobLanes` (`NyxWhistle`), `WhistleThreadsImpl` (`NyxData`): the lane of a conversation is its whistle DID's grants, uploads and downloads, with the organisation as target, read from the thread at each request; `clear()` forgets every account's places, onion host and `blob/1` judgement when the session ends; the main `BlobControl` and the clearnet `BlobHttpClient` are never given a whistle blob | Done | TorWhistleBlobLanesTest | TorWhistleBlobLanesTests, WhistleThreadsImplTests, WhistleIsolationTests |
| Transfer lanes | `TransferLane`, `TransferStore` and `DownloadStore` queries by lane, `TransferRunner(lane:)`, `ItemUploader` and `ItemDownloader` by lane | `TransferLane` (`main`, `whistle`), `TransferStore.queue(lane:conversationId:)`, `queuedConversations(lane:)`, `unfinished(lane:)`, `DownloadStore.downloading(lane:)`, `TransferRunner(lane:networkReady:)` with per-conversation phase locks and `conversationsWithWork()`, `ItemUploader` and `ItemDownloader` taking `whistleLanes`: a whistle item with no lane stays off the main lane; the whistle descriptor goes on its link and waits for no main socket; a message or download whose link is down is passed over; a pass made while Tor is not ready is not counted as stalled; `TransferManager` cancels, deletes and stops the whistle lane too; `WhistleBlobDeletes` goes on past an account whose link is down, asks an account at its link's authentication and no other, and reaches the held accounts in the turns of the transfers | Done | TransferStoreTest, ItemUploaderTest, ItemDownloaderTest, TransferRunnerTest, TransferManagerTest, WhistleBlobDeletesTest | TransferStoreTests, DownloadStoreTests (`downloadingByLane`), ItemUploaderTests (`whistleOverRelay`), ItemDownloaderTests (`whistleOverRelay`), TransferRunnerTests, TransferManagerTests (`tapOnWhistleItemGoesToItsLane`, `whistleLaneFollowsLockAndPin`), WhistleBlobDeletesTests (`otherAccountsGoOn`), MessageRepositoryImplAttachmentTests (`whistleDescriptorGoesOnItsLink`) |
| Foreground transfer loops | `transfer/WhistleTransfers.kt`, `transfer/DialTurns.kt` | `WhistleTransfers` (`NyxWhistle`): a preparing, a sending and a downloading loop for each whistle thread and each chat with a mailbox, run only in the foreground, a retry waits for Tor to be ready; no job, no notification and no platform scheduler. A whistle account at every level, and a mailbox at Maximum, reaches the network in turns of one line (`ChatTurns`, shared with the blob deletes): one chat at a time, a gap of 2 to 30 s after the one before ended, the first after a return or an unlock too; a turn starts only with something ready for the network (a message that waits for a session, an invitee or a token is not), looks again once its link is up (90 s at most) and is that chat's to the end of its download, its upload and its descriptor, each step bringing the link up again if it closed. Without a link (a dial the turn asked for is given up while Tor is down) or with work left, the chat comes again after a time drawn at random (30 to 120 s at first, both ends doubling with each further time, up to 5 to 10 min) or at its link's authentication, and the whole line rests as long after turns in a row that did not get through; a turn that moved something ends that. A mailbox turn waits until the main account has nothing left to send (a time drawn between 10 and 20 min at most, and once for an upload that does not end) and then a gap of its own. An upload or a descriptor of the main lane owes the next turn a gap, a whistle's too. An upload or a descriptor of the main lane owes the next turn a gap, a whistle's too. Tor coming back owes a gap too, and the whistle links, as the mailbox links at Maximum, then dial a gap apart. Leaving the app or the lock drops every turn, the blob deletes' too, and every delete still being asked; a delete on a link that is up is asked at once, in no turn, before any turn, and no account's ask waits for another's answer. A link the background closed keeps no wake, request or send that lost it, so that no account dials with the main one at the return: at every return the main account connects first and each whistle's poll follows 5 to 45 s later. A mailbox's turn that comes before its link's moment after the return resumes it at once. An upload the mediator takes a few bytes at a time holds the other chats' turns while the app is open: it delays them and names nobody, and a floor on the speed would break slow uploads over Tor. What the person just sent or tapped in that one chat runs at once, until it has left or the app leaves the foreground. A share or a forward to several chats, a scheduled send and every resend but the person's Retry go through the turns. At Maximum, a copy of a file that may go to other chats too draws its padded size from its own class and the two above (`ItemPreparer.classes(from:image:)`). A single forward and a message sent again at Maximum are copies too and draw the same way, so no state is kept for it. Padding classes do not hide a very large file: with no larger class to draw, its copies keep one size. **Differences:** iOS starts nothing by itself in a mailbox chat's downloads, so there are no automatic downloads to line up | Done | WhistleTransfersTest | WhistleTransfersTests, TransferManagerTests (`handSendKicksItsChat`, `sendNotByHandIsQueued`, `cancelHandsTheChatBack`), SharedSourceCopiesTests (`copiesDrawTheirClass`) |
| Directory and logos over Tor | `data/directory/DirectoryTransport.kt` (`TorDirectoryTransport`, `DirectoryTorException`), `OrgDirectoryDataSource.kt`, `OrgLogoFetcher.kt` | `DirectoryTransport` and `DirectoryTorError` (`NyxNetwork`), `TorDirectoryTransport` (`NyxWhistle`), `OrgDirectoryDataSource(transport:)`, `OrgLogoFetcher(transport:)`: the list, an organisation's entry and a logo are asked for by path on the isolation key `nyx-directory`, over the onion hosts in order, after Tor is started with the saved bridges, woken and held with `TorHold.directory` and ready within 90 s; the pinned session reaches neither; the signature checks are unchanged. **Difference:** the 15 s timeout of the directory calls is gone with Android's (a Tor session's own 60 s applies) | Done | TorDirectoryTransportTest, OrgDirectoryDataSourceTest, OrgLogoFetcherTest, DirectoryOverTorOnlyTest | TorDirectoryTransportTests, OrgDirectoryDataSourceTests (`clearnetNeverContacted`), OrgLogoFetcherTests (`asksByPath`), WhistleIsolationTests (`directoryOverTorOnly`) |
| No advertise, no wake | no whistle class, no wake kind `0x02` | `DidClass.whistle`, `ReceiveDidSource.whistle` and wake kind `0x02` are gone; the attribute reader treats a whistle row as nothing to advertise | Done; a wake that names `0x02` reads as none | WakePayloadTest | WhistleNeverAdvertisedTests, ReceiveDidAttributesReaderTests, WakePayloadTests (`whistleVector`), PushWakeHandlerTests, TransportFixtureTests (the advertise members) |
| Foreground and background | links follow the process lifecycle; no push and no background work for a whistle | `ProcessLifecycleVisibility`; on the foreground Tor wakes first, then each link polls once after a random delay; in the background the held `delivered` receipts are flushed first, then the sockets close and Tor sleeps, unless the app is on screen again by then | Done | WhistleLinksTest | WhistleLinksTests, ProcessLifecycleVisibilityTests |
| Hold | `TorHold.WHISTLES` for as long as the session lasts | `WhistleLinks.askTor` holds `TorHold.whistles` until the session ends; the directory holds `TorHold.directory` the same way (`TorDirectoryTransport.ready`) | Done | WhistleLinksTest, TorDirectoryTransportTest | WhistleLinksTests, TorDirectoryTransportTests (`startsTor`) |
| Settings hold | `TorHold.SETTINGS`, taken by a start from the Tor screen and released when the screen is left | `TorRepositoryImpl.start()` takes `TorHold.settings`, `release()` ends it; `TorSettingsViewModel` releases it once when the screen is cleared, after the call in flight | Done | TorSettingsViewModelTest | TorSettingsViewModelTests (`leavingReleases`, `startInFlightIsReleasedAfter`, `applyInFlightRunsToItsEnd`), TorRepositoryImplTests (`releaseEndsTheScreensHoldOnly`) |
| Session end | links end with the session; the wipe wipes Tor | `onSessionClosed()` retires every origin, closes every socket and stops Tor; the device wipe ends the links and wipes Tor | Done | WhistleLinksTest, WebSocketInitializerSessionTest | WhistleLinksTests (`sessionClosed`), WebSocketInitializerWhistleSessionTests (the links start after the handlers and end before the disconnect) |

Not ported: the backup of packed whistle frames (they are not backed up). The busy handling
(`WhistleRepositoryImpl+Busy`) and the delete of a whistle blob with a message deleted for everyone
(`MessageDeletionRepositoryImpl`) are ported.

## Storage

Settings, Storage: what Nyx keeps on the phone, per chat, "Delete media older than...", "Clear this
chat on this phone", the daily auto-delete and the "Phone is almost full" banner. nyx-android
paths are under `app/src/main/java/com/nyx/nyxchat`, at `35611c3`, and `domain/storage`,
`data/storage` and `ui/storage` are the packages ported, with the backup reminder that
`StartStorageWorkUseCase` and `StoragePreferences` also start and hold on Android (`bbdb3f7`,
`7fb1e27`; the later `git log` of those files, to `35611c3`, holds only the two squashed commits
that carry them): `domain/backup/BackupReminder.kt`, `PendingBackupRequestStore.kt`, the
reminder's row, view model and notifier (see the backup reminder below).

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Models and ports | `domain/storage/StorageModels.kt`, `StorageRepository.kt` (`StorageClock`, `FreeSpaceSource`, `StorageSettings`, `StorageWorkScheduler`), `LowSpacePolicy.kt` | `NyxDomain/Storage`: `StorageTotals`, `ChatStorageUsage`, `StorageUsage`, `MediaAge`, `AutoDeletePeriod`, `MediaRemoval`, `AutoDeleteResult`, `ClearChatResult`, `StorageRepository`, `FreeSpaceSource`, `StorageSettings`, `StorageWorkScheduler`, `LowSpacePolicy` | Done | LowSpaceTest | LowSpaceTests |
| Use cases | `domain/storage/usecase/StorageUseCases.kt` | `GetStorageUsageUseCase`, `GetChatStorageUsageUseCase`, `DeleteOldMediaUseCase`, `ClearChatOnThisPhoneUseCase`, `GetAutoDeletePeriodUseCase`, `SetAutoDeletePeriodUseCase`, `RunAutoDeleteUseCase`, `GetLowSpaceBannerUseCase`, `DismissLowSpaceBannerUseCase`; each that reads the time takes `NyxClock`, where Android's `StorageClock` is its own port | Done | LowSpaceTest, AutoDeleteJobTest | LowSpaceTests, AutoDeleteJobTests |
| Auto-delete job | `domain/storage/AutoDeleteJob.kt` (`AutoDeleteOutcome`), `domain/backup/BackupReminder.kt` (`StartStorageWorkUseCase`) | `AutoDeleteJob`, `AutoDeleteOutcome`, `StartStorageWorkUseCase` (it also starts the reminder's count, before the wait for the session) | Done | AutoDeleteJobTest | AutoDeleteJobTests |
| Repository | `data/storage/StorageRepositoryImpl.kt`, `StorageFootprint.kt` (`DataPartitionSpace`, `SystemStorageClock`), the queries of `RemovableMediaRow`, `ConversationFileRow` and `ConversationMessageCount` | `StorageRepositoryImpl`, `StorageFootprint` (the database files, `attachments/` and the caches and `tmp/`), `DataPartitionSpace`; the queries are `AttachmentStore.getRemovableMedia(before:states:conversationId:now:)`, `getLocalFilesByConversation()`, `markMediaRemoved(attachmentId:localFile:from:to:)` and `MessageStore`'s `getMessageCounts()`, `getClearableItems(_:now:)`, `getFailedMessageIdsWithItems`, `deleteClearableMessages(_:now:)`, `getAutoDeletableItems(before:now:)`, `deleteAutoDeletableMessages(before:now:)`, `clampUnreadCount`, with `RemovableMediaRow`, `ConversationFileRow` and `ConversationMessageCount` in `NyxPersistence/Records/StorageRows.swift`; `AttachmentFileStore` gained `attachmentsBytes()`, `tmpBytes()` and `sizeOf(_:)` | Done; the free space is `volumeAvailableCapacityForImportantUsageKey` of the data volume (`DataPartitionSpace`), the total its `volumeTotalCapacityKey` | StorageRepositoryImplTest | StorageRepositoryImplTests (see below), StorageQueriesTests (iOS's own, the queries over a real database) |
| Settings | `data/storage/StoragePreferences.kt` | `StoragePreferences`: the `nyx_storage_settings` defaults suite, with `auto_delete_period`, `low_space_dismissed_at`, `last_auto_delete_at`, `backup_reminder_interval` (monthly until chosen), `last_backup_at`, `backup_reminder_started_at`, `backup_last_reminded_at` and, iOS's own, `backup_reminder_pending_at`, the enums under their Kotlin names; it conforms to `StorageSettings` and `BackupReminderSettings` | Done; a plain defaults file, as Android's plain preferences file, since the background task reads the period, and the reminder is planned, before a session exists | | StoragePreferencesTests (iOS's own) |
| Daily work | `data/storage/StorageWork.kt` (`WorkManagerStorageScheduler`, `AutoDeleteWorker`, `StorageWorkerFactory`) | `BackgroundStorageWorkScheduler` and `AutoDeleteWorker` over `BGTaskScheduler` (see below); `refresh()` also asks `BackupReminderPlanning` to plan the reminder, as Android's `refresh()` enqueues its reminder work | Done | | StorageWorkTests (iOS's own) |
| Backup reminder, domain | `domain/backup/BackupReminder.kt` (`BackupReminderInterval`, `BackupReminderSettings`, `ReminderDecision`, `BackupReminderPolicy`, `BackupReminderNotifier`, `RunBackupReminderUseCase`, `StartBackupReminderUseCase`, `GetBackupReminderIntervalUseCase`, `SetBackupReminderIntervalUseCase`), `CreateBackupUseCase`'s stamp of `last_backup_at` | `NyxDomain/Backup/BackupReminder.swift`: the same names, plus `BackupReminderPolicy.nextDue(...)`, `BackupReminderPlanning` and `BackupReminderPlanner`; `CreateBackupUseCase` takes the settings, a clock and the scheduler (see below) | Done; see the backup reminder below | BackupReminderTest | BackupReminderTests |
| Pending request | `domain/backup/PendingBackupRequestStore.kt`, `ui/notification/PendingBackupRequestStoreProvider.kt` | `PendingBackupRequestStore` (`awaiting`, `offer()`, `claim()`), made once by `AppContainer.pendingBackupRequestStore` | Done; the notification's response offers the request and the main screen claims it once the session is open, with no trampoline | | PendingBackupRequestStoreTests (iOS's own) |
| Reminder notifier | `ui/notification/BackupReminderNotifierImpl.kt`, `BackupReminderActivity.kt`, `NotificationChannelRegistry`'s `backup_reminder` channel | `BackupReminderNotifierImpl` (NyxPush) over `UserNotificationCenter.schedule(_:)`, `ScheduledNotification`, `SystemUserNotificationCenter.request(for:timeZone:)` (see below) | Done; no channel (see Push, Channels), the category tells its tap | | BackupReminderNotifierImplTests, SystemUserNotificationCenterTests (iOS's own) |
| Reminder row | `ui/backup/BackupReminderRow.kt`, `BackupReminderViewModel.kt`, `SettingsScreen`'s `backupReminderRow` slot and `MainScreen`'s claim of the request | `BackupReminderRow`, `BackupReminderSheet`, `BackupReminderViewModel`, `BackupReminderUiState` in FeatureSettings; the sheet is drawn by `SettingsStateView` over the tab, as the other modals are; `MainTabView` runs `AppShell.openBackupWhenRequested()` while the session is open | Done | | BackupReminderViewModelTests, SettingsScreenModelTests, BackupReminderTapTests, BackupReminderWiringTests |
| Screens | `ui/storage/StorageScreen.kt`, `StorageChatScreen.kt`, `StorageComponents.kt` (`ChoiceSheet`, `StorageConfirmSheet`, `UsageLine`) | `FeatureSettings/Storage`: `StorageScreen`, `StorageChatScreen`, `ChoiceSheet` (over `LockTimeoutItem`, as Android's is shaped like the lock-timeout sheet), `StorageConfirmSheet`, `UsageLine`; the frame is `BackupScaffold`, which nyx-android reuses for these screens and which NyxDesignSystem holds for the backup screens and these (no feature module sees a sibling) | Done | | |
| View models | `ui/storage/StorageViewModel.kt`, `StorageChatViewModel.kt`, `StorageWorkViewModel.kt`, `LowSpaceBannerViewModel.kt` | `StorageViewModel`, `StorageChatViewModel`, `StorageWorkViewModel` in FeatureSettings, `LowSpaceBannerViewModel` in FeatureChats; none works in `init` (see below) | Done | | StorageViewModelTests, StorageChatViewModelTests, StorageWorkViewModelTests, LowSpaceBannerViewModelTests (iOS's own) |
| Banner | `ui/storage/LowSpaceBanner.kt`, over the chat list | `LowSpaceBannerView` over the list in `ChatsStateView`; `ChatsScreen` takes the banner's view model and `onOpenStorage` | Done | | LowSpaceBannerViewModelTests |
| Settings row and routes | `SettingsScreen`'s `StorageSection`, `Destinations.STORAGE`, `STORAGE_CHAT_ROUTE` | The "Storage" section between Security and Privacy; `SettingsEvent.navigateToStorage`, `SettingsScreen`'s `onStorage`; `Destinations.storage`, `storageChatRoute(_:)`, `AppDestination.storage` and `.storageChat`, both past onboarding; `ScreenNavigation.storage` and `.storageChat(_:)` | Done; Android's `SettingsScreen` calls its `NavigationHandler` itself, here the view model sends the event, as it does for Change PIN and Terms | | SettingsViewModelTests, SettingsScreenModelTests, NavigationTests |
| "No longer available" | `AttachmentStatus.UNAVAILABLE`, `AttachmentUi`'s `TransferState.EXPIRED` mapping (`029055c`) | `AttachmentStatus.unavailable`: an item whose transfer state is `EXPIRED`, which a removal also leaves, says `attachment_state_unavailable`, and is not a failure; the organisation's own expiry keeps `.expired` | Done | AttachmentUiTest | AttachmentUiTests, AttachmentUnavailableTextTests (iOS's own) |
| Attachment fixes | `transfer/TransferJob.kt`, `ItemUploader.kt`, `TransferRunner.kt`, `PrepareService.kt` (`9db65ad`, `ad70b30` as `35611c3` has it) | `TransferJob` (a `store:` closure; the re-arm of an upload pass that ends with an item still to upload; the withdrawal of an unstarted preparation when there is no session), `ItemUploader`, `TransferRunner`, `PrepareService` (see below) | Done | TransferJobTest, ItemUploaderTest, TransferRunnerTest, TransferManagerTest | TransferJobTests, ItemUploaderTests, TransferRunnerTests, PrepareServiceTests, TransferManagerTests, TransferWorkerTests, UserTransferJobServiceTests |
| A parked transfer recovers by itself (`9042a10`) | `transfer/TransferRunner.kt`, `transfer/TransferManager.kt`, `transfer/TransferJob.kt`, `data/websocket/WebSocketManager.kt` (`probeAfterControlTimeout`), `data/websocket/control/MediatorControlClient.kt` | `TransferRunner` (the wait for the socket at the dispatch gate, the one immediate grant retry), `TransferWatchdog` with `TransferManager` (`rescheduleLater()`, `rescheduleOnNextEvent()`), `TransferJob`, `WebSocketManager.probeAfterControlTimeout(_:)`, `MediatorConnectionWriter`, `MediatorControlClient` (see below) | Done | TransferRunnerTest, TransferManagerTest, TransferJobTest, WebSocketManagerConnectionTest, MediatorControlClientTest | TransferRunnerTests, TransferManagerTests, TransferJobTests, WebSocketManagerConnectionTests, MediatorControlClientTests |

The auto-delete task, the one place the platforms differ in more than wording:

- Android's `WorkManagerStorageScheduler` enqueues one unique periodic work a day
  (`ExistingPeriodicWorkPolicy.KEEP`) that `AutoDeleteWorker` runs. `BGTaskScheduler` has no
  periodic work, so `BackgroundStorageWorkScheduler` submits one `BGProcessingTaskRequest`
  (`com.nyx.nyxchat.storage.autodelete`, `BackgroundStorageWorkScheduler.autoDeleteTaskIdentifier`,
  no network, no external power, earliest start a day on) and `AutoDeleteWorker` submits the next
  one each time a run ends: a day on when the pass ended, an hour on when it failed or the system
  ended it (`BGTaskScheduler` has no back-off of its own). `refresh()` keeps a request that is
  pending, and cancels it when the period is off, as `KEEP` and the cancellation do.
- The identifier is in `BGTaskSchedulerPermittedIdentifiers` of `App/Info.plist`, which
  `AppBundleTests` holds to the scheduler's constant, and `NyxAppDelegate` registers its launch
  handler before the launch ends, with the transfer tasks' (`launchHandler(_:otherwise:)`, a
  handler isolated to no actor, `AutoDeleteWorker.handle(_:)`). `UIBackgroundModes` already lists
  `processing`.
- The system runs a processing task only while the device is idle, which in practice is a phone
  left on its charger, so a phone that rarely idles may never run it. The PIN runs the pass too:
  `StorageWorkViewModel.start()`, from the signed-in shell (`MainTabView`), runs
  `StartStorageWorkUseCase` once the PIN is in: it refreshes the schedule and runs the pass
  when the setting is on and the last pass that ran to the end is over a day old, as Android's
  `StorageWorkViewModel` does at the first shell. The pass waits for Navia to open
  (`SessionOpenWaiting`, `AuthenticationStateManager.waitUntilSessionOpen()`): the shell shows a
  frame or two before Navia is ready, and a pass that asked then would end `noSession` with the
  shell's single start spent. Android starts the pass in the view model's `init`, with no wait. The setting's description says so
  (`storage_auto_delete_description`, an iOS wording in `scripts/l10n/ios_overrides.json`).
- The encrypted database is not touched while the app is locked: `AutoDeleteJob` asks
  `SessionUsableCheck` first, the job and its use case are built by closures that run only past
  that check, and a task launched in a process nobody unlocked ends reporting done with the next
  day's task submitted, having built nothing (`AutoDeleteWorker`'s `noSession`).
- `StoragePreferences.clear()` forgets every setting, the reminder's too, and `refresh()` then
  takes the pending task back (the period reads off) and plans the reminder, which finds no count
  and takes its notification back, for the wipe of a phone: Android's wipe deletes `shared_prefs/`
  with the file.
- One run holds the work at a time: a second launch of the task while one runs completes at once,
  not done. The system's expiration cancels the pass, which is cancelled in the middle of a
  removal without settling a row whose file is still on the disk (`StorageRepositoryImplTests`'
  cancelled-removal case), and the task is submitted again for an hour on.

The backup reminder, where iOS differs (`BackupReminderTests`, `BackupReminderNotifierImplTests`,
`BackupReminderTapTests`, `BackupReminderWiringTests`):

- Android's reminder is a daily periodic work that decides at the time it runs and posts at once.
  Nothing of an iOS app runs at a time of its own, so the reminder is one `UNNotificationRequest`
  the system shows at an instant the app names (`UNCalendarNotificationTrigger`, not repeating), set
  again each time the settings change: `RunBackupReminderUseCase` asks `BackupReminderPolicy` for
  the first instant its `decide` is not `.nothing` (`nextDue`: one interval after the last backup,
  or after the start of the count when there is none, and not within one interval of the last
  reminder), at least a minute from now (`minimumLead`, so a reminder due now does not show over
  the screen the user is on), and sets it, or takes the pending one back when there is none.
  `decide` is Android's, line for line, and is asked for the text.
- The instant the reminder is set for is `backup_reminder_pending_at`, written only once the
  system accepted it. A plan that finds it passed counts the reminder as shown and moves it to
  `backup_last_reminded_at`; a plan that takes the reminder back (the interval off, no count) or
  that the system refuses drops it, so a reminder that never showed does not push the next one out
  and a user who turns notifications on later is still reminded. A value still ahead is the
  pending reminder the next plan replaces, so a backup or a change of the interval replans
  cleanly. A user who revokes notifications between two plans, with the reminder set, has it
  counted as shown, since the app cannot tell a notification the system dropped from one the user
  saw.
- The plan runs when the settings change (`SetBackupReminderIntervalUseCase`), a backup finishes
  (`CreateBackupUseCase`), the PIN is in (`StartStorageWorkUseCase`) and the wipe clears the
  settings: each is `StorageWorkScheduler.refresh()`, which asks `BackupReminderPlanner` (one plan
  at a time, in the order asked) and, with no count started, takes the reminder back. A plan
  replaces the reminder waiting and leaves the one on screen, since the PIN is often the first
  moment the user could notice it (Android's `refresh()` keeps its work and never re-runs the
  check); the one on screen goes when the reminder is taken back, and when a backup was made since
  it showed. A phone left locked for longer than its interval gets one reminder, not one for each
  interval.
- `CreateBackupUseCase` records `last_backup_at` and refreshes only when the archive succeeded and
  the file went where the user chose (`delivered`): Android writes the user's file from the start;
  iOS writes a file of its own and then offers it in the document picker, which the user can
  dismiss, and a dismissed backup is discarded (`CreateBackupViewModel`).
- The notification asks for nothing: it reads `UserNotificationCenter.settings()` and sets nothing
  for a user who has not allowed notifications (the dialog belongs to the setup and to Settings,
  `NotificationPermissionRequester`). Its text is generic: "Time to back up", and the days since
  the last backup or that there is none, in the language picked in Nyx at the time of the plan
  (`backup_reminder_title`, `backup_reminder_never`, `backup_reminder_days_ago`), with a category
  (`com.nyx.nyxchat.backup-reminder`), an identifier (`nyx.backup-reminder`) and a thread of its
  own, passively, with no sound and no `userInfo`. `notification_channel_backup_reminder` has no
  use on iOS.
- Android's non-exported trampoline activity parks a `PendingBackupRequestStore` request and starts
  the app; here `NyxAppDelegate`'s response handler tells the reminder apart by its category
  (`AppShell.handleNotificationTap(categoryIdentifier:userInfo:)`, so a forged `userInfo` never
  opens Create backup) and offers the request, which `MainTabView` claims through
  `AppShell.openBackupWhenRequested()` while the session is open, with `launchSingleTop`: a tap on
  a locked app opens Create backup after the PIN. The store holds the request in memory for an
  hour, as Android's does.
- `StartStorageWorkUseCase` starts the count before it waits for the session, since the plan reads
  plain preferences only; `StartBackupReminderUseCase` does it on the first look at the Settings
  tab (`BackupReminderViewModel.onAppear()`), as Android does at the section's first look. The
  view model reads nothing in `init`.
- Android's `BackupReminderTest` is ported under its names (its `StartStorageWorkUseCase` case with
  the new `reminder:` argument), and nyx-android has no test of `PendingBackupRequestStore`, the
  notifier, the row, its view model or the trampoline; iOS adds the tests named above. The UI
  test `SettingsUITests.testBackupReminderStaysAfterARelaunch` (not run, see UI tests) changes the
  interval in the sheet and finds it after a relaunch; `BackupReminderViewModelTests` holds the
  choice across a new view model.

Where the view models differ: Android reads in `init`; iOS builds nothing in `init` (SwiftUI runs
a screen's initializer on every evaluation of its parent, so a discarded view model would read
too). `StorageViewModel.refresh()` runs each time the screen is on screen and when the app comes
back to the front, which is Android's `LifecycleResumeEffect`, `StorageChatViewModel.onAppear()`
once, `LowSpaceBannerViewModel.refresh()` each time the Chats tab is on screen and when the app
comes back, and `StorageWorkViewModel.start()` once. A read that a newer one overtakes is dropped,
so an old answer never lands over a newer one, and a dismissal takes the read in flight with it, so
the banner does not return. A confirmation taps through once: the pending age or confirmation is
cleared and `isWorking` set before the job starts, so a second tap finds nothing to do.

Cases ported another way, and what iOS adds:

- `AutoDeleteJobTest`: ported under its names, `a failing pass asks WorkManager to retry and does
  not count as a run` as `a failing pass asks the platform to retry and does not count as a run`.
  Not portable: `a closed key gate in the session check is no session` and `any exception from the
  session check, a locked database say, is no session and deletes nothing`. `SessionUsableCheck` on
  iOS does not throw (`checkSessionUsable()` answers false for a locked session), so there is no
  thrown check to map; the closed gate met part-way through a pass is ported
  (`a pass that meets the closed key gate part-way is retried, with nothing counted as done`). iOS
  adds the cancelled pass (cancelled, not retried), the schedule the PIN refreshes, and the
  schedule `SetAutoDeletePeriodUseCase` refreshes.
- `LowSpaceTest`: all five cases, and iOS adds a dismissal stamped in the future by a clock set
  back, and that the footprint is not read while there is room or the banner is dismissed.
- `StorageRepositoryImplTest`: all twenty-five cases under their names. iOS adds the cases its suite
  names (a cancelled removal, the sort tie of two chats, nothing on the disk, a blob's age counted
  from its upload, a cancel the outgoing attachments refused), over the real encrypted database
  and temporary directories.
- `StorageFakes` is `Tests/Support/StorageFakes.swift` (`FixedClock`, `FakeFreeSpace`,
  `InMemoryStorageSettings`, `CountingScheduler`, `FakeStorageRepository`, `BuiltFlag`), shared by
  the domain, data and feature tests, with `InMemoryStorageSettings` holding the reminder's
  settings too, and `RecordingReminderNotifier` and `CountingReminderPlanner` for the reminder.
- nyx-android has no test of `StorageViewModel`, `StorageChatViewModel`, `LowSpaceBannerViewModel`
  or `StorageWorkViewModel`, of the DAO queries, of `AutoDeleteWorker` or of `StoragePreferences`; iOS adds
  `StorageViewModelTests`, `StorageChatViewModelTests`, `StorageWorkViewModelTests`,
  `LowSpaceBannerViewModelTests`, `StorageQueriesTests`, `StoragePreferencesTests` and
  `StorageWorkTests` (the task's identifier, the next day's task, no session, a failed pass, the
  system's expiration, a second launch, the queue the handler runs on). The Android worker's
  WorkManager wiring has no counterpart to test; `ProcessingStorageTask`, the wrapper of a
  `BGProcessingTask`, cannot be built outside the system and is the one part of the task not
  covered (`StorageWorkTests` runs `AutoDeleteWorker` over a fake task).
- `AttachmentUiTest`: the expired image case now says `unavailable`
  (`an expired or removed image says it is no longer available and offers nothing`).
- `ItemUploaderTest`, `TransferJobTest`, `TransferRunnerTest`, `TransferManagerTest`: the cases the
  fixes added, under their names, and the `TransferJob` constructor change in the manager's,
  worker's and job service's tests. `PrepareServiceTests` adds that a refused start, a pass that
  ends `retry` and the time running out each arm the reschedule, and that a pass that ends
  otherwise does not.
- `SettingsViewModelTests` and `SettingsScreenModelTests` add the Storage event and its routing,
  `NavigationTests` the two routes (and that both count as past onboarding), and `NavigationTests`
  (`storageScreens`) opens Storage from Settings and comes back.

The attachment fixes, in one place:

- A pass that ends with an upload still to do re-arms the next connection (`TransferJob`, as
  Android's `rearmUpload`), unless the session is no longer usable, and a read that fails is logged
  by its type. A job that finds no session withdraws a preparation that has not started, so its
  tries are not spent (`TransferPassRunning.preparationNotStarted()`).
- `ItemUploader` fails an item of an unknown conversation type as not accepted when its message
  still exists, and treats it as gone only when the message is gone.
- A prepare-only pass spends its tries under the same stall limit as any pass: iOS's
  `TransferRunner` has no separate branch for it, as Android's has none since `35611c3`; the
  earlier branch of `ad70b30` is not ported because Android's current code replaced it.
- `PrepareService` arms the reschedule when its start is refused, when a pass still ends `retry`
  after its own reruns and when its time runs out (`rescheduleLater()`), so a preparation the
  system did not run is asked for again at the next connection or foregrounding. A pass that ends
  `retry` is first run again by the service itself, after `rerunDelay`, up to `maxStalledPasses`
  passes in all, so an unreadable pick reaches `retriesSpent` and shows Retry in about eight
  seconds rather than "Preparing" until four more connections or foregroundings
  (`PrepareServiceTests`).

A parked transfer recovers by itself, in one place:

- The first media send could stay on "Sending" until the user cancelled and sent again: a pass
  that ended waiting parked on `TransferManager`'s flag, and only a later connection or foreground
  start cleared it. iOS had the same mechanism: the dispatch gate and every grant answer that
  names the next connection ended the pass, and `rescheduleLater()` only set the flag.
- The upload pass waits up to `AppConstants.WebSocket.sendWaitForAuth` for the socket before the
  descriptor, and asks for a grant once more at once, once per message in a run, when the first
  request found no usable connection and the socket is authenticated again. A second such answer
  ends the pass, which is not a stalled pass. The whistle lane does neither: its grants and its
  descriptor go on the account's own link, not on the main socket.
- `TransferWatchdog` reschedules a parked queue while the app is visible, the socket authenticated
  and the session usable: after 5 s, then twice the last delay up to 60 s as the flag is armed
  again. A connection, a foreground start, a send, a cancel and the PIN start it at 5 s again;
  `stopForLock()` and the logout clear it. It runs on the manager's own `Clock`, so the tests move
  it with a `TestClock`. A platform refusal of a job arms it too, which covers a
  `BGContinuedProcessingTask` request that throws while a pass runs (`TransferScheduler`).
- A pass that ends `retry` arms the next event only (`rescheduleOnNextEvent()`), in the job and in
  `TransferWorker.scheduleRetry(_:)`, so the platform's back-off stays the delay between such
  passes; the worker's `rescheduleLater()` is left to a run the system ended for its time.
- A control request that times out asks the socket manager to probe that connection
  (`MediatorConnectionWriter.probeAfterControlTimeout(_:)`), in the foreground only and whatever
  the time away, so a half-open socket redials and the transfer picks up the new connection.
- Tests: the Android cases of the five classes, each behaviour once. Not ported as their own case:
  the lost wake-up of `TransferManagerTest` (the same path as the first watchdog case: the flag
  armed with no event after it), that the watchdog does not run for good (the back-off case counts
  the clock's sleeps), the grant that does not retry when the socket stays down
  (`mainPassEndsAtFirstWait`, which also reads the wait), and that a probe ACKed by a slow
  mediator keeps its socket (`WebSocketManagerConnectionTests.probeAnswered`, the same `probe`).
  iOS adds the refused job case (`watchdogRetriesARefusedJob`).

## Backup

The backup archive: the byte format in `NyxArchiveFormat` (NyxCore), the ports and models in
`NyxDomain/Backup`, the raw row access in `NyxPersistence/Backup`, and the exporter, importer and
file streams in `NyxBackup` (NyxKit). nyx-android paths are under
`app/src/main/java/com/nyx/nyxchat`, at `35611c3`. The screens, the restore flow and the wiring
of the archive in the composition root follow the archive's table, under Screens and wiring; the
transfer between two phones is the next section's, and its screens are here.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Header | `data/backup/ArchiveHeader.kt` | `ArchiveHeader` (86 bytes, `NYXARCH1`, both modes, the key-cost caps of passphrase mode) | Done | ArchiveFormatTest | ArchiveFormatTests; ArchiveHeaderFixtureTests (the header cases of `backup_archive_fixture.json`, which nyx-android's own `ArchiveHeader` wrote and refused) |
| Records | `data/backup/ArchiveWriter.kt`, `ArchiveReader.kt` | `ArchiveWriter`, `ArchiveReader`, `RecordType`, `ArchiveError`, `ArchiveWriteError` | Done | ArchiveFormatTest | ArchiveFormatTests, ArchiveRecordFixtureTests (a full archive of each mode, with an unknown `0x7E` record and a media file, from nyx-android's writer) |
| Tink stream | Tink 1.23.0 `AesGcmHkdfStreaming(key, HmacSha256, 32, 1 MiB, 0)` | `TinkStreamingAead`, over CryptoKit (`AES.GCM`, `HKDF`) | Done | | TinkStreamingAeadTests (the 40-byte stream header, the length and the SHA-256 of each case at the segment boundaries, against Tink's own output with the salt and nonce prefix fixed) |
| Rows | `data/backup/RowCodec.kt` | `RowCodec`, `RowValue`, `ArchiveRow`, over NyxProtocol's org.json port; `AndroidBase64`, which decodes as `android.util.Base64` does (padding optional, foreign bytes skipped) | Done | | RowCodecTests, AndroidBase64Tests |
| Navia record | `NaviaManager.kt` (private `naviaRecord`) | `NaviaRecord` | Done | | NaviaRecordTests |
| Key and tag | `data/backup/BackupCrypto.kt`, `data/navia/Argon2Params.kt`, `NaviaManager.deriveBackupKey` | `BackupCrypto` over `Argon2Kdf` (`NaviaArgon2Kdf`, Navia's `deriveKeyArgon2id`), on the NFKC UTF-8 of the passphrase (`precomposedStringWithCompatibilityMapping`) | Done | BackupCryptoTest | BackupCryptoTests (all but the case below) |
| Scope | `data/backup/ExportScope.kt` | `ExportScope`, `TableSpec`, `NaviaCategory`: the whistle exclusion, failing closed; the exporter reads the `whistle_accounts` registry for the DID in each value (`ExportScope.load`'s `whistleAccountDids`; the store keeps a record written through `insert` as the JSON encoding of its text, which the registry, `pending_whistles` and `pending_connections` readers unwrap), which joins the whistle DIDs, and never carries it, and an entry that names no DID stops the export; a disappearing or view-once message and what hangs off it is not carried, `message_pending_ops` is not carried | Done | ExportScopeTest | ExportScopeTests, BackupArchiveTests (a whistle DID only the registry names, and the entry without a DID), NaviaManagerBindingTests (the registry entry as the real store exports it) (and the answers nyx-android's own `ExportScope` gave for the DIDs, secrets, entries and rows of `backup_archive_fixture.json`, with the DIDs whose code units differ from their canonical equivalents) |
| Settings | `data/backup/BackupPrefs.kt` | `BackupPrefs`, `BackupPrefKeys`, `UserBackupPrefsStore` over `SecurePreferences` (`getStringsWithPrefix` is new there) | Done; `voice_playback_speed` is the voice note speed (`PlaybackSpeedRepositoryImpl`, in the same `SecurePreferences`), `link_previews_enabled` is the link preview setting (`LinkPreviewSettingRepositoryImpl`) and `incognito_keyboard_enabled` the incognito keyboard switch (`IncognitoKeyboardSettingRepositoryImpl`), carried the same way; `theme_mode` is the palette choice, which a restore applies through `ThemeModeStore` when it names one of the three modes, and undoing a restore resets | | BackupPrefsTests, AndroidArchiveTests (the settings record of Android's archive) |
| Restore flag | `data/backup/RestoreMarker.kt` | `RestoreMarker`, `UserRestoreMarker`: `restore_pending` in `SecurePreferences`, a Keychain item written before `saveLong` returns | Done | | BackupArchiveTests (the interrupted-restore cases) |
| Exporter | `data/backup/BackupExporter.kt` | `BackupExporter`, over `BackupDatabase.readSnapshot`: one read transaction held while the bytes are written | Done | BackupArchiveTest | BackupArchiveTests |
| Importer | `data/backup/BackupImporter.kt` | `BackupImporter`: the order, the journal (`F` for a placed file, `N` for a Navia key, `P` for a preference the restore added and `E` for the device epoch it set, each field written as `java.net.URLEncoder` writes it, `JournalField`) and the undo of the brief, over `BackupDatabase.write`; the manifest's `app_schema` is `AppDatabaseSchema.androidVersion` (24), never `version`; the time of the newest message the archive held (`SENDING` and `SCHEDULED` rows not counted, `0` for none) is written to `RestoredHistory` before the settings and cleared with the rows when the restore is undone | Done | BackupArchiveTest | BackupArchiveTests |
| Archive service | `data/backup/BackupArchiveImpl.kt`, `RestoreRecoveryImpl` | `BackupArchiveImpl`, `RestoreRecoveryImpl` | Done | | BackupArchiveImplTests |
| Streams | `java.io.InputStream`/`OutputStream` of the picker's URI | `ArchiveByteSource`, `ArchiveByteSink` (NyxDomain), `FileArchiveSource` (a coordinated read, a magic check, a security scope released exactly once), `FileArchiveSink` (`0600`, synced on `close()`, closed unsynced on `cancel()`, closed and removed on `discard()`, which the callers of a failed or cancelled write run) | Done | | FileStreamsTests |
| Database access | `RoomDatabase.query`, `openHelper`, `clearAllTables()` | `BackupDatabase`, `BackupSession` (`NyxPersistence/Backup`), over `NyxDatabase.read` and `write` | Done | | BackupArchiveTests (a real encrypted database) |
| Navia entries | `NaviaManager.exportEntries`, `importEntries` | `NaviaManager.exportEntries`, `importEntries` over `NaviaBinding` and Navia 1.6.0's `RawEntry` | Done | | NaviaManagerTests, NaviaManagerBindingTests |
| Recovery phrase | `domain/backup/RecoveryPhrase.kt` (`RecoveryWordlist`, `RecoveryPhrase`, `PhraseProblem`), `res/raw/bip39_english.txt` and its licence | `RecoveryWordlist`, `RecoveryPhrase`, `PhraseProblem` (`FeatureBackup/Phrase`), the list and its licence in `FeatureBackup/Resources/Wordlist`: 128 bits of entropy and 4 bits of their SHA-256 as 12 indices, held in a `SecretBytes` and wiped; a typed text is split on `Character.isWhitespace` or `isSpaceChar` and folded for A-Z only, and checked in the order count, word, checksum; the canonical phrase (lowercase words, single spaces) is the Argon2id input, unchanged | Done | RecoveryPhraseTest, BackupCryptoTest (the derived-key column) | RecoveryPhraseTests (the list's sha256 and licence, the fixture's phrases, refusals and untidy texts), NaviaArgon2KdfTests (the keys) |
| File name | `domain/backup/BackupStreams.kt` (`backupFileName`) | `backupFileName(year:month:day:)` (NyxDomain), as `LocalDate.toString` writes the year | Done | | BackupFileNameTests |
| Work hold | `domain/backup/BackupWorkHold.kt` | `BackupWorkHold` | Done | BackupWorkHoldTest | BackupWorkHoldTests |
| Recovery | `domain/backup/RestoreRecovery.kt` | `RecoverInterruptedRestoreUseCase`, `RestoreRecovery` | Done | RecoverInterruptedRestoreUseCaseTest | RecoverInterruptedRestoreUseCaseTests |
| Fake | `ui/backup/TestBackupArchive.kt` | `TestBackupArchive` (NyxTestSupport) | Done | | CreateBackupViewModelTests, RestoreFileViewModelTests, RestoreTransferViewModelTests, SendTransferViewModelTests, BackupWiringTests |

The fixtures come from nyx-android's code, not from the Swift: `scripts/fixtures/backup/generate.sh`
compiles `ArchiveHeader`, `ArchiveWriter`, `ArchiveReader`, `RowCodec`, `ExportScope`,
`BackupPrefs`, `RestoreMarker`, `Argon2Params`, `RecoveryPhrase`, `backupFileName` and `ThemeMode`
(nyx-android `ed92f704`) and runs them against Tink's own `AesGcmHkdfStreaming`; nothing in
`backup_archive_fixture.json` is edited by hand. `recovery_phrase_fixture.json` and
`room_38.json` are nyx-android's own files, copied. `ios_archive_fixture.bin` is the one file the
Swift code writes (`BackupArchiveFixtureTests`, with fixed salts); `generate.sh --check` opens it
with nyx-android's `ArchiveHeader`, Tink and `ArchiveReader` and holds its records to the ones the
fixture lists, so a build that writes bytes Android cannot read stops there
(`Packages/NyxCore/Tests/Fixtures/PROVENANCE.md`).

Where iOS differs:

- **A cancelled call returns a failure, where Android's rethrows.** `BackupArchive.create` and
  `restore` do not throw (Swift's `async` has no `CancellationException` to let through a
  `Result`-returning call). A cancelled task sets the flag the work loops read and wakes the
  stream the work is blocked on; the restore then undoes what it wrote, as a failure does, and
  answers `BackupFailure.io`, which the cancelled caller drops. `BackupArchiveTests` has the
  case where the read is blocked after every row went into the open transaction.
- **Low RAM.** Android writes its Argon2id cost at 64 MiB on a low-RAM device
  (`ActivityManager.isLowRamDevice`) and at 128 MiB elsewhere. iOS writes 128 MiB, 3 passes and 1
  lane on every device, since every iPhone that runs iOS 17 has the memory, and reads 64 MiB to
  128 MiB on every device, the range Android's reader takes (`BackupCryptoTests`).
- **Secrets are not wiped.** Android fills the Navia values and the key with zeros once written.
  A Swift array and a CryptoKit key cannot be wiped in place, so they are dropped, and the doc
  of `BackupCrypto` and `NaviaRawEntry` says so.
- **Argon2id is a stand-in in the tests.** Navia has no JVM build, so the passphrase archive of the
  fixture is sealed under the first recovery phrase of `recovery_phrase_fixture.json` and the key
  that file holds for it, which `NaviaArgon2KdfTests` derive through Navia
  (`recoveryPhraseKeys`); the archive tests run over a hash, as Android's `BackupCryptoTest`
  answers `deriveBackupKey`.
- **Restore atomicity.** The archive carries no vault key. `KeyVault.create(pin:)` at PIN setup
  makes fresh keys and a vault that is not committed; the restore needs the gate open and
  `onboarding.getPin()` set, and ends with `saveOnboardingProfile`, which writes the setup flag
  last and then commits the vault. A crash before that leaves the vault uncommitted, so the next
  PIN setup draws new keys and `deleteStrayStores()` removes the database and the Navia store;
  `recoverInterruptedRestore` still removes the placed files and the flag.
- **Staging.** Android keeps the restore's journal and staged media in `noBackupFilesDir`. iOS keeps
  them in a directory the composition root hands the importer, which the importer excludes from
  backups as it makes it (`BackupArchiveTests`; the source ratchet of `BackupRulesTests` lists
  `BackupImporter`).
- **Media names.** The importer checks a name against `^[A-Za-z0-9_-]{1,64}\.nyxb$` byte by byte
  (`BackupImporter.isMediaName`), and a repeated name is `Corrupt`, as Android's `Set` insert is.
- **Typed words and keys are strings.** Android wipes the `CharArray`s of the words a user types and
  of the canonical phrase, and the transfer's key, once the work is done. A Swift `String` cannot
  be wiped, so the view models drop them, and `RestoreFileViewModelTests` has no wipe case. The
  phrase itself is not a string: it is held as indices in a `SecretBytes` and wiped, which
  `CreateBackupViewModelTests` and `RecoveryPhraseTests` read through `phraseWords`.
- **The recovery phrase screens.** The words are drawn by `PhraseGrid`, which picks the most
  columns (three, two or one) in which every word fits its cell (`ViewThatFits` over
  `EqualWidthRow`, in place of Compose's measuring `Layout`). The suggestions under the restore
  field are a row that scrolls sideways, in place of a `FlowRow`. Copy goes through
  `SensitivePasteboard` (`localOnly`, expiring after 60 seconds), where Android's `PhraseClipboard`
  marks the clip sensitive and clears it itself when it is still its own; iOS has no per-app
  clipboard flag, and the system removes the item. The fields ask for an ASCII keyboard with
  autocorrection off and refuse the keyboards of other apps (`blocksThirdPartyKeyboards`), the
  counterpart of `NoPersonalizedLearning`. The screen stays on, and the app lock is held off, from
  the phrase until the write ends; five minutes without a tap wipes the phrase and returns to the
  form (`CreateBackupViewModelTests`, over a test clock). Screenshots are protected as they are
  everywhere else in the app.
- **The picker comes after the archive.** Android's `CreateDocument` picker chooses the file and
  the archive is written into it. iOS's exporting picker takes a file that exists, so the archive is
  written to a document of the export directory (`ExportedBackupOutput`), the picker saves a copy
  where the user chooses, and the document is deleted when the picker is done (`deliver()`,
  `discard()`). A dismissed picker returns to the phrase, which is kept until the backup is saved.
- **The erase runs in the process.** Android ends the process with `AppRestarter`, which lands on
  Welcome. iOS closes the database and Navia, empties the folders the wipe names (`attachments`,
  `tmp`, `picks`, `directory` and the restore's staging), erases the vault, the database, Navia's
  store, every Keychain service and the push keys and state, forgets the storage settings and takes
  the backup reminder and the auto-delete task back (`resetState`), and forgets the superseded flag
  only once all of it succeeded (`onErased`, so a failed erase leaves the flag for the Superseded
  screen's retry) (`DeviceWipeImpl`, `AppContainer.makeDeviceWipe`, `BackupReminderTapTests`); `ErasedPhoneRouting` then clears the back stack to Welcome, which reads the
  note (`ErasedNoticeStoreImpl`, a file outside the wiped folders). There is no `WipeMarker` and no
  `OldInstallProbe`.
- **The foreground is a hold, not a service.** `TransferForegroundHold` keeps the idle timer
  disabled and takes one background task while any backup, restore or transfer session is open;
  the system ending the task cancels the backup or the restore (their `onExpiry`), and a transfer
  session's expiry does nothing, as its connection goes with the suspended app. The screens also
  keep the screen on (`keepScreenOn`), so the two overlap. `TransferSessionsImpl`'s `onStart` and
  `onFinished` start and stop the hold.
- **The database opens for the restore.** Android's Room opens on first use. A restore during
  onboarding runs before the session is authenticated, so the container's archive and recovery
  open the database first (`DatabaseOpeningBackupArchive`, `DatabaseOpeningRestoreRecovery`).
- **`last_backup_at` is written when the file is delivered.** `CreateBackupUseCase` stamps it and
  plans the reminder again only for an archive that succeeded and that the document picker saved
  (see Storage, the backup reminder).
- **`start()` returns nothing.** Android's `start()` answers whether the session began, which no
  caller reads.
- **The deferred lock is not logged.** FeatureLock has no log.
- **The reason a restore failed.** Welcome draws it in `errorTextSoft` of the palette, as
  Android's `WelcomeScreen` does since U35.
- **FeatureBackup reads FeatureContacts.** The new phone's code scanner is FeatureContacts' camera
  controller and preview, which are public for it.
- **Back.** The scaffold shows no back arrow while a job runs and there is no `BackHandler`: iOS's
  edge swipe is the stack's.
- **Debug paste field.** The transfer screen of a debug build has a field and a button to paste the
  code in (`NyxTestTags.transferPasteCode`, `transferUseCode`), with literal English strings, as the
  simulator has no camera. A release build has neither.
- **Not part of the iOS app:** `WipeMarker`, `OldInstallProbe` and `AppRestarter` (iOS has no
  restart loop; see Keys, Uninstall), Bonjour discovery and `BGContinuedProcessingTask`.

Not ported:

- `BackupCryptoTest`'s `BackupKeySource.Session(ByteArray(31))` throwing
  `IllegalArgumentException`: `BackupKeySource.SessionKey` stops the process with a precondition,
  which a test cannot observe. Its doc says so.
- `RestoreFileViewModelTest`'s `the passphrase array is wiped once the restore ends` and the
  wipe half of `CreateBackupViewModelTest`'s `the backup runs with the passphrase and media on by
  default, then wipes the passphrase`: a Swift `String` cannot be wiped in place, so the
  passphrase is dropped, not zeroed (see Where iOS differs). The rest of both cases is ported, as
  `the backup runs with the passphrase and media on by default` and the restore's own cases.
- `CreateBackupViewModelTest`'s and `RestoreFileViewModelTest`'s wipe of the typed word and phrase
  arrays, for the same reason, and the cases of a wrong PIN, which are the PIN prompt's own
  (`PinStepUpPromptTests`).
- `DeviceWipeImplTest`'s `with the key gate closed the stores cannot be built, and the files and
  keys still go`: the stores are closures, and a closure that throws is `a store that fails to
  close does not stop the files and the keys going`; what the app's closure does with a gate that
  is closed is `BackupWiringTests`' `closing the stores of a phone that never opened them builds
  and opens nothing`, which is also Android's `a store that is not open is not opened just to be
  closed`.

### Screens and wiring

The screens and view models of `ui/backup`, `ui/transfer` and `ui/welcome` are in `FeatureBackup`
(`Create`, `RestoreFile`, `Transfer` and `Superseded` folders, `Components` for the fields) and in `FeatureOnboarding` (the restore part of Welcome and the route after the PIN),
over NyxDesignSystem's components, among them `BackupScaffold`, and tokens and the strings of the existing catalog. The wiring
is NyxAppCore's (`AppContainer+Backup`, `Backup/`, `AppShell+Screens`, `DestinationView`,
`AppRootView`), and the wipe, the erased note and the foreground hold are `NyxData/Backup`.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Create backup | `ui/backup/CreateBackupViewModel.kt`, `CreateBackupScreen.kt`, `BackupComponents.kt` (`BackupScaffold`) | `CreateBackupViewModel` (`CreateBackupUiState`, `CreateBackupPhase`, `CreateBackupEvent`), `CreateBackupScreen` (the form, the PIN, `PhraseStep`, `ConfirmStep`), `PhraseGrid`, `PhraseTextField`, `ProgressPanel`, in `FeatureBackup`, over NyxDesignSystem's `BackupScaffold` | Done; the picker comes after the archive and the recovery phrase screens differ in their parts (see Where iOS differs) | CreateBackupViewModelTest | CreateBackupViewModelTests, CreateBackupScreenTests |
| Restore from a file | `ui/backup/RestoreFileViewModel.kt`, `RestoreFileScreen.kt` | `RestoreFileViewModel` (`RestoreFileUiState`, `RestoreFilePhase`, `RestoreFileEvent`), `RestoreFileScreen` (`fileImporter` over `[.data]`, one field for the phrase, up to four suggestions, the three refusals before the file is opened); a cancel while the restore runs cancels it and routes by its outcome, so one that had committed goes home and is never left on Welcome, and the open of the file does not hold the cancel back | Done | RestoreFileViewModelTest | RestoreFileViewModelTests, RestoreFileScreenTests |
| Send a transfer | `ui/transfer/SendTransferViewModel.kt`, `SendTransferScreen.kt` | `SendTransferViewModel` (`SendTransferUiState`, `SendTransferPhase`, `SendTransferFailure`), `SendTransferScreen`; the failure is renamed, as FeatureChat has a `SendFailure` | Done | SendTransferViewModelTest | SendTransferViewModelTests |
| Restore from a transfer | `ui/transfer/RestoreTransferViewModel.kt`, `RestoreTransferScreen.kt` | `RestoreTransferViewModel` (`RestoreTransferUiState`, `RestoreTransferPhase`, `RestoreTransferEvent`), `RestoreTransferScreen` over FeatureContacts' `QrCameraController` and `QrCameraPreview` | Done; a debug build has a field to paste the code in (the simulator has no camera) | RestoreTransferViewModelTest | RestoreTransferViewModelTests |
| Account superseded | `ui/backup/SupersededViewModel.kt`, `SupersededScreen.kt`, `ui/AppContent.kt` | `SupersededViewModel` (`SupersededUiState`), `SupersededScreen`; `AppRootView` shows it in place of the navigation while the flag is true | Done; the erase runs in the process (see Where iOS differs) | SupersededViewModelTest | SupersededViewModelTests |
| Failure texts | `BackupFailure.messageRes()`, `DeviceTransferFailure.messageRes()`, `SendFailure.messageRes()`, `RestoreNotice` | `BackupFailureText` (NyxDesignSystem), `SendTransferFailure.textKey` | Done | | BackupFailureTextTests |
| Welcome, restore | `ui/welcome/WelcomeRestoreViewModel.kt`, `WelcomeScreen.kt` | `WelcomeRestoreViewModel` (`WelcomeRestoreUiState`), `WelcomeContent`'s "Restore or transfer" button, its choice (`InfoModal`) and `RestoreNoticeBanner` | Done; the note of an erased phone is read when the screen first appears, not in the initializer | WelcomeRestoreViewModelTest | WelcomeRestoreViewModelTests |
| After the PIN | `ui/pinsetup/PostPinRouteViewModel.kt`, `PinSetupScreen.kt` | `PostPinRouteViewModel`, `PostPinRoute`, `ScreenNavigation.pinSaved(_:)` | Done | PostPinRouteViewModelTest | PostPinRouteViewModelTests, NavigationTests |
| Restore flow | `domain/backup/RestoreFlowStore.kt`, `CreateBackupUseCase`, `RestoreBackupUseCase`, `RestoreFromTransferUseCase`, `SendTransferArchiveUseCase` | `RestoreFlowStore`, `RestoreMode`, `RestoreNotice`, the four use cases, in `NyxDomain/Backup`; `BackupInput`, `BackupOutput`, `BackupInputOpening` | Done | | RestoreFlowStoreTests, BackupUseCasesTests |
| Recovery at log-in | `ui/login/LogInViewModel.kt`, `ui/pinsetup/PinSetupViewModel.kt` | `LogInViewModel` and `PinSetupViewModel` take `RecoverInterruptedRestoreUseCase`; the container's recovery opens the database first (`DatabaseOpeningRestoreRecovery`) | Done | LogInViewModelTest (its two recovery cases), PinSetupViewModelTest (the save case) | LogInViewModelTests, PinSetupViewModelTests |
| Lock deferral | `security/AppLockObserver.kt` | `AppLockObserver` over `BackupWorkHold`: a lock that comes due while the hold is active runs when the last holder releases | Done | AppLockObserverTest (`should defer the lock while a backup or transfer runs and lock when it ends`) | AppLockObserverTests |
| Retire the device | `domain/transfer/RetireDeviceUseCase.kt` | `RetireDeviceUseCase`, `SessionTeardown`, `ErasedPhoneRouting` (`WelcomeRouting` in the container) | Done | RetireDeviceUseCaseTest | RetireDeviceUseCaseTests, BackupWiringTests |
| Close open whistles | `domain/transfer/usecase/CloseOpenWhistlesUseCase.kt` | `CloseOpenWhistlesUseCase` | Done | | CloseOpenWhistlesUseCaseTests |
| Wipe | `data/transfer/DeviceWipeImpl.kt` | `DeviceWipeImpl` (NyxData), over `InstallReset.erase()`, the push keys and state, `AccountSupersededRepositoryImpl.reset()` | Done; the wipe runs in the process | DeviceWipeImplTest | DeviceWipeImplTests, InstallResetTests, SupersededAndEpochRepositoryTests |
| Erased note | `data/transfer/ErasedNoticeStoreImpl.kt` | `ErasedNoticeStoreImpl` (a marker file in Application Support, outside the wiped folders) | Done | ErasedNoticeStoreImplTest | ErasedNoticeStoreImplTests |
| Foreground | `TransferService`, `TransferForeground` | `TransferForegroundHold` over `ForegroundKeeping` (`UIKitForegroundKeeper`): the screen kept on and a background task | Done; see Where iOS differs | | TransferForegroundHoldTests, BackupWiringTests |
| Archive in the container | `BackupModule` | `AppContainer+Backup` (`backupArchive`, `recoverInterruptedRestore`, `transferSessions`, `socketHold`, `deviceWipe`, `retireDevice()`), `DatabaseOpeningBackupArchive` | Done | | BackupWiringTests, KeyFreeProcessStartTests |
| The picker's files | `ActivityResultContracts.CreateDocument`, `OpenDocument` | `ExportedBackupOutput` (a document of `ExportDirectory` shown in `DocumentPickerPresenter`), `FileBackupInput` (a security-scoped URL, the archive's magic checked) | Done | | BackupWiringTests |
| Routes | `Destinations.BACKUP_CREATE`, `TRANSFER_SEND`, `RESTORE_FILE`, `RESTORE_TRANSFER` | `Destinations`, `AppDestination`, `ScreenNavigation`; the first two are post-onboarding routes | Done | | NavigationTests |
| Settings rows | `SettingsScreen.kt` (`BackupTransferSection`) | `SettingsBackupRow`, `SettingsActions.action(for:)`, with the reminder row (see Storage) | Done | | SettingsScreenModelTests |

Every Android case of these classes is ported under its own name, except the ones named under Not
ported above, and the renames: `a file that cannot be opened ends in an io failure and still stops
the foreground service` is `... and still stops the foreground hold`, `the restore runs under the
foreground service and stops it after, on success and on failure` is `the restore runs under the
foreground hold and stops it after, on success and on failure`, `closes the stores, empties every
directory, then erases the keystore, in that order` is `... then erases the keys, in that order`,
`runs the logout teardown first, then disconnects, wipes, leaves the note and restarts` is
`... and routes` and `a failing wipe reaches the caller, leaves no note and does not restart` is
`... does not route`. `WelcomeRestoreViewModelTest` and `PostPinRouteViewModelTest` keep their
names.

iOS's own cases: `CreateBackupViewModelTests` (a dismissed picker, the app lock held while the
picker is up, the system taking the background time back, a second file refused),
`RestoreFileViewModelTests` (a file that is no archive, a session that does not open after the
restore, a cancelled restore, a second restore refused), `SendTransferViewModelTests` (a QR that
cannot be drawn, rejecting the digits, a retry that is refused, trying again, clearing the view
model), `RestoreTransferViewModelTests` (a session that does not open, the receiving phase, a code
after the end), `SupersededViewModelTests` (nothing starts before the screen asks, an erase that
works), `WelcomeRestoreViewModelTests` (a start destination that cannot be read, the initializer
that does nothing, the note read once), `DeviceWipeImplTests` (the order, the kept folders, the
public init), `TransferForegroundHoldTests`, `BackupWiringTests` and the `AppLockObserverTests`
cases that lock at once with no hold and run a deferred lock once.

iOS's own cases, in `BackupArchiveTests`: the manifest's `app_schema` is nyx-android's Room version
(24) and the file's own version is never written; cancelling a read that is blocked rolls every row
back, undoes the journal and fails the restore; after a failed restore the same collaborators take
a full restore in the same process; a blank display name fails the restore at the settings step
and is undone. In `FileStreamsTests`: the security scope is released on every path (the end, a
cancel, a refusal, a release), and a file that is no archive is refused before a byte is read.

The restore journal is Android's at `9a923a9`. Every field of a line is percent-encoded
(`JournalField`, `java.net.URLEncoder`'s set and its decoder, which fails on a bad escape;
`JournalFieldTests`), so a Navia key or a settings key an archive spells with a tab or a line
break is one key and cannot write the line of another kind. The undo skips a line with fewer than
three fields and one whose fields do not decode, and removes a `P` key only when the backup carries
it (`BackupImporter.isCarriedKey`, over the string, long and boolean keys of `BackupPrefKeys`), so a
journal that names `pin_attempts` or `directory_min_version` leaves them. Android's
`BackupArchiveTest` cases are in `BackupArchiveTests` under their names:
`should journal a settings key the archive spells with a line break as that one key`, `should
journal a navia key the archive spells with a line break as that one key` and `should take back
only the settings an archive may carry when the journal names others`, with `should keep a setting
that was there before the restore, overwritten`, `should keep the epoch that was there before the
restore, overwritten`, `should take back the settings and the epoch it wrote when the setup flag
is not written` and `should take back the settings and the epoch of a restore that died, at the
next start`. The iOS case adds that an epoch the undo cannot clear is kept in the journal for the
next start, and that a malformed line is skipped (`recoversSkippingMalformedLines`).

The wipes of the secrets of a backup are observed, not only written (`BackupWipeTests`). The
Navia values the exporter holds are zeroed once `readSnapshot` returns, before the media stream,
and the importer zeroes the ones it collected right after `importNavia`, as Android's `fill(0)`
does; the test keeps each buffer's address and reads it at the next step, while its owner is still
alive. `FakeNaviaStore` hands out copies for that reason, as the Rust side does. The passphrase's
key and secret (`SecretBytes`) are zeroed after the key derivation. Not observable: the `[UInt8]`
of the derived key `BackupCrypto` holds for one call and the importer's last `defer`, which a test
could read only after the buffer is freed; they are written to be wiped and nothing pins it.
`BackupCrypto`'s `.session` branch no longer wipes: the key is the caller's, its array shares the
caller's buffer, and a wipe of a shared array zeroes a copy-on-write copy and leaves the key.

## Network

The pinned session, the mediator WebSocket, the stateful parts of the control plane, the socket
manager and the advertise writer, in `NyxNetwork` (NyxKit, `Sources/NyxNetwork/Transport`, with
the control plane and the advertise writer in `Sources/NyxNetwork/Transport/Control`, and
`Sources/NyxNetwork/WebSocket`), over the frames of Transport above.
nyx-android paths are under `app/src/main/java/com/nyx/nyxchat`.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Pins | `data/network/security/CertificatePinningConfig.kt` | `CertificatePinningConfig`, `CertificatePin`, `CertificatePins` (`mediatorConfig`, `storageConfig`, `blobHostConfigs`, `allConfigs`; `configForDomain` is ported and has no caller in the app, the ISRG certificate dates) | Done; the mediator is the mediator host on the four Let's Encrypt roots (see Platform differences, Certificate pinning) | CertificatePinsTest | CertificatePinningConfigTests (`CertificatePinsTests`), ATSPinParityTests |
| Pin check | OkHttp's `CertificatePinner`, as `data/network/di/NetworkModule.kt` builds it | `CertificatePinner`, `SubjectPublicKeyInfo`, `ServerTrustPinning` | Done | | CertificatePinnerTests, SubjectPublicKeyInfoTests, ServerTrustPinningTests |
| Pin validator | `data/network/security/CertificatePinningValidator.kt` | `CertificatePinningValidator` | Done but `testConnection` | | CertificatePinningConfigTests |
| Session | `data/network/NetworkConfig.kt`; `NetworkModule.provideOkHttpClient` | `NetworkConfig`, `PinnedSession` (follows no redirect; see Platform differences, HTTP client) | Done | | NetworkLoggingTests, PinnedSessionTests, WebSocketTransportTests |
| Request log | `data/network/interceptor/LoggingInterceptor.kt` | `NetworkLogging`, called by the session's delegate | Done, with less in each line | | NetworkLoggingTests |
| WebSocket | OkHttp's `WebSocket` and `WebSocketListener`; `response.headers.getDate("Date")` of `onOpen` | `WebSocketTransport` (`upgradeDateMillis`), `WebSocketEvent`, `WebSocketConnecting`; `URLSessionWebSocketTransport` (`PingWatchdog`); `HTTPDate` | Done | | WebSocketTransportTests, HTTPDateTests |
| Endpoint | `BuildConfig.BASE_URL_WEBSOCKET` and `FIXED_MEDIATOR_DID` | `MediatorEndpoint`, from `Info.plist` | Done; filled from `Config/Mediator.xcconfig` | | MediatorEndpointTests, AppBundleTests |
| AUTH | `data/websocket/WebSocketManager.kt` `performConnection` (the AUTH), `authenticate`, `calculateReconnectDelay` | `MediatorAuthenticator` (`prepare`, which reads the device epoch for each AUTH; `authenticate`), `MediatorAckWaiting`, `ReconnectBackoff` | Done; an epoch that cannot be read is a retry, never an AUTH without it | | MediatorAuthenticatorTests, WebSocketManagerConnectionTests |
| Control correlator | `data/websocket/control/ControlCorrelator.kt` | `ControlCorrelator` | Done | ControlCorrelatorTest | ControlCorrelatorTests |
| Control client | `data/websocket/control/MediatorControlClient.kt` | `MediatorControlClient`, `MediatorControlError`; the ports `MediatorFramePacking` (Navia) and `MediatorConnectionWriter` (the socket manager) | Done | MediatorControlClientTest (all but `should throw nothing, and pack and write nothing, when the socket DID cannot be read`) | MediatorControlClientTests |
| Forward hints | `data/websocket/control/ForwardHints.kt` | Removed: the mediator wakes the peer for any forward, and the `delivered` receipt rides behind the next frame the user wrote to that peer (`PeerFrameFollower`, `DeliveredReceiptBatcher`); `call_peer` is `call_auth` and `call-relay`'s `sender` is `auth` (feature `call/2`) | Removed | | |
| Advertise writer | `data/navia/MediatorAuthAdvertiser.kt` | `MediatorAuthAdvertiser` (`carriesAttributes`, `advertise(_:request:timeout:)`, `advertiseLater`), in `Transport/Control/`; the ports `MediatorAdvertising` (the writer, as the routing repository takes it) and `ReceiveDidAttributesReading` (the attribute reader, which NyxData implements), in `MediatorPorts.swift` | Done; built by NyxAppCore's `AppContainer` (`mediatorAuthAdvertiser`), the session's attributes read through `SessionReceiveDidAttributes` (see Composition root) | MediatorAuthAdvertiserTest, MediatorAuthAdvertiserAttributesTest | MediatorAuthAdvertiserTests, MediatorAuthAdvertiserAttributesTests |
| Connectivity | `data/repository/NetworkConnectivityRepositoryImpl.kt` | `NetworkConnectivityRepositoryImpl`, over `NWPathMonitorSource`, `ApplicationProcessLifecycle` and `HeadRequestReachability` | Done | NetworkConnectivityRepositoryImplTest | NetworkConnectivityRepositoryImplTests |
| Clock offset | `data/websocket/MediatorClockOffset.kt` | `MediatorClockOffset` (`seed(serverTime:now:)`, `adjust(_:now:)`), in `Sources/NyxProtocol/Transport`; `WebSocketManager.clockOffset(of:)`, one estimate per connection generation, created at each dial and seeded from the upgrade reply's `Date` | Done | InboundReceivedAtTest | InboundReceivedAtTests, WebSocketManagerInboundPipelineTests |
| Socket manager | `data/websocket/WebSocketManager.kt` | `WebSocketManager` (`connect`, `disconnect`, `awaitInboundIdle`, `checkLiveness`, `onDefaultNetworkChanged`, `onDefaultNetworkBlockedChanged`, `sendMessage`, `sendBatch`, `sendOnConnection`, `sendAndAwaitAck`, `sendAndConfirmHandled`, `addMessageHandler`, `removeMessageHandler`, `isConnected`, `isSocketOpen` and their `observe` streams), `WebSocketSendError`; the ports `MediatorSocketNavia` (`MediatorUnpack`, `MediatorUnpackFailure`), `InboxJournaling` (the inbound journal), `DeviceEpochRepository` and `AccountSupersededRepository` (NyxDomain); a 4001 close sets the superseded flag, stops every dial for good and makes `connect()` refuse | Done; the journal's adapter is NyxData's `InboxJournalRecorder` (see Data); built by NyxAppCore's `AppContainer` (`webSocketManager`), the inbound journal read through `SessionInboxJournal` (see Composition root) | WebSocketManagerConnectionTest (all but the four cases below), WebSocketManagerInboundPipelineTest | WebSocketManagerConnectionTests (the epoch and 4001 cases in `WebSocketManagerConnectionTests+Superseded`), WebSocketManagerInboundPipelineTests |
| Wire 2.0 handshake | `data/websocket/WebSocketManager.kt`: the hello, the AUTH with `client {platform, build}`, `min_client` of the session | `WebSocketManager` and `MediatorAuthenticator`: `prepare` (lock check, socket DID, device epoch, a fresh AUTH id), the socket dialled, the AUTH packed with `packDirect` on the server's hello challenge and written, the ACK awaited; `client` is `{platform: "ios", build}`; a pack that fails is logged as `AUTH could not be packed (<type>)` and the socket dropped for the backoff | Done | WebSocketManagerConnectionTest (dial cases) | WebSocketManagerConnectionTests, MediatorAuthenticatorTests |
| Peer send confirmation | `data/websocket/WebSocketManager.kt` `sendRouted`; `MessageRepositoryImpl.sendConfirmed` | `WebSocketManager.sendRouted(hint:frames:)` (one `AckResult` per `RoutedFrame`: `acked`, `nacked(code:retryAfterSeconds:)`, `timedOut`, `notConnected`, `failed`), `WebSocketRepository.sendRouted` (throws `MediatorNackedError` or `SendUnconfirmedError`), `MessageRepositoryImpl.sendConfirmed`: a message is `sent` only on the ACK of its forward id; `update_required` holds it `sending`; `rate_limited` holds it outside the shared queues for `retry_after_s` and sends it again under a new id; any other NACK or no answer is `failed` for the outbox, which replays it after the reconnect; the sweeps of `RetryFailedMessagesUseCase` (`releaseHeldUntilCancelled`) release the held sends when the mediator takes the build again | Done | WebSocketRepositoryImplTest | MessageRepositoryImplMediatorAnswerTests, WebSocketRepositoryImplTests, WebSocketManagerConnectionTests, RetryFailedMessagesUseCaseTests, WhistleRepositoryImplTests |
| Unproven senders and the clock | `data/websocket/WebSocketManager.kt` inbound stage | A frame Navia cannot unpack (a sender it cannot prove, a fault of the frame) reaches no handler and is ACKed by its delivery id; an expired or not yet valid frame is the clock's verdict: settled only on an authenticated connection, never before the AUTH ACK, and it raises `clockFault` (`WebSocketRepository.observeClockFault()`) until a frame unpacks again | Done | WebSocketManagerInboundPipelineTest | WebSocketManagerInboundPipelineTests |
| Update required | `domain/websocket/model/UpdateRequired.kt`, `ui/update/UpdateRequiredHost.kt` | `UpdateRequired` and `WebSocketRepository.updateRequired`/`observeUpdateRequired()`; `UpdateNotice` (`NyxDomain/WebSocket`: the full-screen state and its read-only dismissal), `UpdateRequiredViewModel` and `UpdateRequiredScreen` ("Update Nyx to keep sending", an App Store link and "Keep reading"), drawn over the app by `AppRootView`; after "Keep reading" a strip with the composer line and Update stays above the signed-in app (`UpdateReadOnlyBanner`, `UpdateNotice.isReadOnly`); the composer is disabled with a short line (`ChatUiState.isSendingHeld`, `ChatStatusBanner.updateRequired`); the release probe runs every `AppConstants.Mediator.releaseProbeInterval` on an open connection and on reconnect; `AppConstants.Update.appStoreID` names the App Store page | Done | | UpdateNoticeTests, UpdateRequiredViewModelTests, ChatViewModelTests (update required) |
| Flexible update banner | `ui/update/FlexibleUpdateViewModel.kt`, `FlexibleUpdateBanner.kt`, `data/repository/FlexibleUpdateRepositoryImpl.kt` | `UpdateBannerViewModel` and `UpdateBannerView` (`FeatureChats`), over the chat list: the quiet "A new version is available" banner with one Update button that opens `AppConstants.Update.appStoreURL`, and a close button that remembers the build (`StoragePreferences.dismissedBuild`, `UpdateDismissals`). The newest build is the soft update the mediator names at each AUTH (`WebSocketRepository.observeSoftUpdate()`); an urgent one has no close button. The banner stays hidden while the mediator names none, for a build that was dismissed, and while a required update is up; while `appStoreURL` is nil it shows without its Update button. No download or restart step: the App Store installs. Not Play's `AppUpdateManager` | Done | FlexibleUpdateViewModelTest | UpdateBannerViewModelTests, StoragePreferencesTests |
| Error handling (U23: F6 EB items) | `ui/base/BaseViewModel.kt` `showBanner`, `AppError.ActionFailed`, `ui/chat/ChatViewModel.kt` (`restoreDraft`), `ui/chats/ChatsViewModel.kt`, `ui/selection/ConversationSelection.kt`, `domain/chat/usecase/SendMessageUseCase.kt` | `BaseViewModel.showBanner(_:retry:)` and `AppError.actionFailed(messageKey:)`, mapped by `BannerMessage`; a failed send keeps the draft and its reply and says so (`ChatViewModel.restoreDraft`), the send itself runs as a task of its own so leaving the chat does not cancel it (`SendMessageUseCase`); a banner that offers an action, such as Retry, stays eight seconds and runs it on a tap (`AppBannerViewModel.errorAction`, `ErrorBanner`); the chat list keeps its last list on a stream failure and shows Retry, in the banner and, with no list held, in the list (`ChatsViewModel.onRetryLoadConversations`, `ChatsContentPath.loadFailed`), and the Whistles tab does the same (`WhistlesViewModel.onRetryLoadWhistles`, `WhistlesRenderPath.loadFailed`), a failed search shows its own state (`SearchMessagesUseCase` throws, `ChatsUiState.searchFailed`); delete, mute, search and bulk list actions say they failed (`ConversationSelection` through the error handler, `ChatViewModel` transient messages); onboarding, PIN, login and QR scan failures say so in the screen's own words; a language that was not set goes back, a create-backup the system interrupted fails as `interrupted`, a share with files that could not be copied says so, a locked start retries the saved language at the first foreground, a stopped capture session restarts, a reconnect wait is spread 25 % either way | Done; see "Platform differences" for what Android has and iOS has not (whistle open resend) | SendMessageUseCaseTest, ChatsViewModel tests, ConversationSelectionTest | SendMessageUseCaseTests, ChatViewModelTests, ChatsViewModelPortTests, ChatsScreenModelTests, ConversationSelectionTests, GlobalModalManagerTests, LogInViewModelTests, CreateBackupViewModelTests, MediatorAuthenticatorTests |
| Clock fault banner | | `ClockFaultBanner` (`NyxDesignSystem/Components/Banners.swift`), shown by `AppBannerViewModel` after the AUTH when `clockFault` is set and cleared when a frame passes | Done; iOS only | | BannerTests |
| ACK tracker | `data/websocket/AckTracker.kt` | `AckTracker` | Done | AckTrackerTest | AckTrackerTests |
| Unpack attempts | `data/websocket/UnpackAttempts.kt` | `UnpackAttempts` | Done | UnpackAttemptsTest | UnpackAttemptsTests |
| Liveness monitor | `data/websocket/WebSocketLivenessMonitor.kt` | `WebSocketLivenessMonitor` (`isInForeground`, `start`), over the `AppLifecycleSource` the composition root hands in (`ApplicationLifecycleSource` in the app) and `PathMonitorDefaultNetworkSource` (`DefaultNetworkTracker`) | Done | WebSocketLivenessMonitorTest (all but the three cases below) | WebSocketLivenessMonitorTests, DefaultNetworkTrackerTests |
| Navia ports | `NaviaManager`, as `WebSocketManager` and `MediatorControlClient` call it | `NaviaManager`'s conformance to `MediatorFramePacking` and `MediatorSocketNavia` (`NaviaManager+MediatorPorts.swift`), over `NaviaManager.isFrameFault` and `NaviaManager.failureName(of:)` | Done | WebSocketManagerInboundPipelineTest, WebSocketManagerConnectionTest and MediatorControlClientTest (the Navia exceptions they throw through the mocked `NaviaManager`) | NaviaManagerMediatorPortsTests |
| Coroutine parts | `CompletableDeferred`, `withTimeoutOrNull`, `MutableStateFlow` | `AsyncOneShot`, `withTimeoutOrNil`, `StateBroadcast` | Done | | TransportSupportTests |

`MediatorControlClientTest`'s case of a socket DID that cannot be read has no port:
`MediatorDidRepository` does not throw on iOS. The control client's and the socket manager's
ports stand in for NyxNavia's `NaviaManager` (see Navia), which conforms to them in NyxNetwork,
since NyxNavia cannot see NyxNetwork; `WebSocketManager` is the control client's
`MediatorConnectionWriter`. `InboxJournaling` stands in for Android's `InboxJournalDao`; its
adapter is NyxData's `InboxJournalRecorder` over `InboxJournalStore` (see Data), which the
composition root hands the manager when it builds it and starts the monitor.

The advertise writer sits in NyxNetwork beside the control client it sends through, and reads the
database through `ReceiveDidAttributesReading`, which NyxData's `ReceiveDidAttributesReader`
implements, since NyxNetwork cannot see NyxPersistence. Android's
`dagger.Lazy<ReceiveDidAttributesReader>` is the writer's `attributes` closure, called only when an
advertise carries attributes. The routing repository takes the writer as `MediatorAdvertising`,
which its tests fake as Android's mock it.

Cases with no port, or ported another way:

- `WebSocketManagerConnectionTest`: `a binary frame the listener queues as disconnect lands keeps
  the generation it arrived on` has no port, since `WebSocketTransport` hands a binary frame on as
  text, so the listener has one path for both. `should redial a socket lost in the background
  while a call is engaged`, `should dial in the background while a call is engaged although the
  foreground reported the network lost` and `should redial a socket lost in the background while a
  call is engaged although the foreground reported a block` have none either: calls are out of
  scope on iOS, so the manager has no `EngagedCallHook` and the background pause has no exception.
  `should skip the liveness check when the socket DID cannot be read` reads none from a repository
  that answers nil, as iOS's does not throw. `should reconnect when a socket fails before its dial
  has finished` emits the failure before the dial returns the socket, which is where a transport
  can report it. `no other frame lands between a batch's frames` holds a write inside the fake
  socket on one thread and checks from another that no frame lands within 10 ms. Where Android
  runs the test scheduler until idle, a case waits until `WebSocketManager.activeJobCount` shows
  the dials, probes and redials it expects.
- `WebSocketLivenessMonitorTest`: `a refused registration is tolerated, nothing is unregistered at
  the close, and the foreground check still works` and `a missing ConnectivityManager is tolerated`
  have no port: an `NWPathMonitor` always exists and its start cannot be refused. `the blocked
  status is not passed on below API 31, which does not report every unblock` has none: every iOS
  the app runs on reports the block (`DefaultNetworkTracker`). The cases of the end of the
  background time are iOS's own.
- `WebSocketManagerInboundPipelineTest`: a step Android takes with `advanceUntilIdle()` waits until
  `WebSocketManager.inboundBacklog` is zero, and the frames Android queues before the test
  scheduler runs wait behind a frame whose unpack the test holds. The session-close cases run a
  real `NaviaManager` over a fake instance (`HandlerNavia`), where Android mocks
  `DidComInterface`'s construction; the multi-threaded cases yield a random number of times where
  Android's handlers sleep.
- `MediatorAuthAdvertiserTest` and `MediatorAuthAdvertiserAttributesTest`: every case is ported
  under its name. The attribute cases run the real `ControlCorrelator` and `MediatorControlClient`
  over NyxTestSupport's `FakeFramePacker` and `FakeConnectionWriter`, which answer each control frame
  on the correlator as Android's stubbed `sendOnConnection` does, and the 30 s wait on a
  `TestClock`. `two changes of one DID go out one after the other` waits on
  `MediatorAuthAdvertiser.waiterCount(for:)` for the second advertise to queue, where Android runs
  the test scheduler; `a change asked for in the background returns at once` holds the attribute
  read on a gate, so the writer's task cannot have written before the check. The ports add the
  unreadable switch and attributes, the cancellations while reading the attributes and while waiting
  for a DID's turn, the refusal line by its wire code, the failed advertise logged without its DID,
  and the background advertise of a blank DID.

The mediator on the mediator host, the superseded close and the mediator's received time
(nyx-android commits `e1a392f`, `5061e4c`, `7ad7104` and `52885ca`), test by test:

- Ported under their names: `CertificatePinsTest` (as `CertificatePinsTests`, with the certificate
  dates and Kotlin's case folding of a host added), `MediatorEndpointRepositoryImplTest`,
  `GetMediatorServiceEndpointUseCaseTest`, `InboundReceivedAtTest` (as `InboundReceivedAtTests`,
  `MediatorClockOffset` included), `ConversationDaoTest`'s `updateTimestamp_neverMovesActivityBack`
  and `updateTimestamp_pullsATimeAheadOfNowBackBeforeComparing` (in `ConversationStoreTests`), and
  the added cases of `InboundMessageJsonTest`, `MediatorEnvelopeTest`,
  `IncomingChatMessageHandlerTest`, `IncomingAttachmentMessageHandlerTest`,
  `WhistleRepositoryImplTest` (the auto reply and the close note stamp), `ChatRowsTest` (the
  arrivals, which are a helper only; see below) and `WebSocketManagerInboundPipelineTest`.
- `WebSocketManagerConnectionTest`: the AUTH carries the epoch, leaves it out, stops for good on a
  4001 close and still reconnects after any other code, all four ported under their names in
  `WebSocketManagerConnectionTests+Superseded`. `should stop reconnecting when 4001 arrives as the
  closing frame` has no port: `WebSocketTransport` reports the close once, when the handshake
  completes (`closed`), with no earlier closing event. The port adds that an unreadable epoch is a
  retry and not an AUTH without it, that the epoch is read again for each AUTH, and that a
  superseded phone neither dials on a foreground nor connects.
- `BlobControlTest`, `BlobHttpClientTest`, `BlobUrlPolicyTest`, `QrScanViewModelTest`,
  `InviteRepositoryImplTest`, `WhistleRepositoryImplTest` and `GroupRepositoryImplAdvertiseTest`:
  the host and origin literals are the new ones. The last four add cases of the origin that is
  not configured, which Android has no build for: no DID is minted, stored or sent. The blob
  client's cases add that the relay host is pinned.
- `GroupRepositoryImpl`'s other test classes (`Cancellation`, `DuplicateInvite`, `EndedKeys`,
  `Hint`, `Inviter`, `KnownMemberAccept`, `Leave`, `Members`, `OwnLeave`, `Reinvite`, `Remove`,
  `RosterOutbox`, `TwoGroups`) and `GeneratePairwiseDidUseCaseTest`: Android only adds the
  `MediatorEndpointRepository` mock to their constructors, or changes an endpoint literal. iOS's
  `GroupHarness` hands the origin to the repository for all of them, and none of their cases
  reads it. `GroupRepositoryImplErrorTextTest` has no iOS suite at all.
- `MessageRepositoryImplIncomingTest`, `MessageRepositoryImplOutboxTest` and
  `OutgoingAttachmentRepositoryImplTest`: Android changes the mock's `updateTimestamp` signature
  (`any()` for the new `now`). iOS runs these on a real database, so the signature has no case to
  change; `MessageRepositoryImplIncomingTests` adds the two cases of the store's rule.
- The backup and transfer half of `5061e4c` is ported: `SupersededViewModelTest`,
  `CreateBackupViewModelTest`, `RestoreFileViewModelTest`, `RetireDeviceUseCaseTest`,
  `DeviceWipeImplTest`, `PostPinRouteViewModelTest` and `WelcomeRestoreViewModelTest` (see Backup,
  Screens and wiring).
- `ChatRowsTest`'s arrival cases test `messageIdsOf` and `countArrivals`, ported with them in
  `FeatureChat/ChatRows.swift`. The control they serve, Android's jump-to-latest button and its
  unseen counter, is `JumpToLatestButton` and `ArrivalTally` (`ChatListWindowing.swift`), which
  call the two (see Platform differences, Chat window).
- No test dials the mediator host: `ATSPinParityTests` holds `Info.plist` to
  `CertificatePins`, and the pin cases run on the roots' dates.

iOS's own cases of the mediator's clock: `HTTPDateTests` (the three HTTP date formats of OkHttp's
`Headers.getDate`), `WebSocketTransportTests`' case of the upgrade reply's `Date`, and the
pipeline case where the `Date` seeds the offset a queue of old frames is moved by.

Not ported here: OkHttp itself: the session and the WebSocket are `URLSession`'s.

The final pass over nyx-android `9a923a9`, test by test:

- `MediatorDialPolicyTest`: ported as `MediatorDialPolicyTests`, over `PinnedSession.refusal(for:)`
  and the pins the app ships. A URL that does not parse never reaches iOS's policy, which takes a
  `URL`; the ones that parse with no scheme or no host are refused.
- `WebSocketManagerConnectionTest`: `should not dial when a 4001 close lands between the first
  look at the flag and the lock` and `should not dial when the hold lands between the first look
  and the lock` are `should not dial when a 4001 close lands between connect's check and its dial`
  and `should not dial when a hold lands between connect's checks and its dial`. iOS reads the
  flag under `stateLock` from memory only (`isSupersededInMemory`), as the Keychain read of
  `isSuperseded` may block, and `supersededStoreReadHoldsNoLock` probes the lock from another
  thread on every store read. The four dial cases of the pinned host are
  `MediatorDialPolicyTests` and `PinnedSessionTests` (`refusesAnUnpinnedHost`,
  `refusesAPlainSocketToAPinnedHost`, and the plain `ws://` loopback dials the other cases make
  with pins not required, as a debug build does). `should dial a mediator host a pin names over
  wss` has no port: it needs a TLS server with a certificate the pins name, and the pin check
  itself is `ServerTrustPinningTests`.
- `MediatorEnvelopeTest`: both `received_at` cases are in `MediatorEnvelopeTests` under their
  names (`noReceivedAtWithoutJSONMember`, `receivedAtOfTheWrapperOnly`), and iOS and Android take
  the time from a delivery frame with a `json` member only.
- `BackupArchiveTest`: see the restore journal under Backup.
- `TransferLoopbackTest`: no new case. A server cancelled before its job starts must still wipe
  the key pair and the pre-shared key; on Android it does not (`job` is set after the bind). On
  iOS a `Task` cancelled before it starts still runs its body, which closes the listeners and
  wipes, so the gap Android had is not there: `TransferBehaviourTests`'
  `cancelBeforeTheTaskStartsWipesThePsk` and `cancelDuringTheBindsWipesThePsk` pin it through the
  `onSecrets` probe of `TransferServer`.
- `SendTransferViewModelTest`: `a failure while the whistles close holds the socket down never`
  is in `SendTransferViewModelTests` under its name.
- `StorageRepositoryImplTest`: the whistle guard cases of 1c941a7 are in
  `StorageRepositoryImplTests` under their names. A whistle source's own uploaded item is kept from
  a clear, media removal and auto-delete only while the organisation can still fetch it
  (`MessageStore.whistleBlobFetchable`, Android's `WHISTLE_BLOB_FETCHABLE`): no fetch report yet
  (`NONE` is none), and within `blobRetention` of `uploaded_at`, or of the message when no upload
  time is kept, at the `now` the repository passes down. A refused, expired, corrupt or stale item
  goes as before. `StorageQueriesTests` pin the predicate per query (`removableKeepsFetchableWhistleItems`,
  `removableOffersEndedWhistleItems`, `removableOffersStaleWhistleItems`,
  `clearKeepsFetchableWhistleItems`, `clearTakesEndedWhistleItems`,
  `autoDeleteKeepsFetchableWhistleItems`, `autoDeleteTakesEndedWhistleItems`,
  `autoDeleteStaleWhistleItemByMessage`) and that a direct chat's item is still taken
  (`autoDeleteTakesDirectChatUploadedItems`).
- `PrepareServiceTest`: the four reruns are `PrepareServiceTests`' `should run a pass that ended
  backing off again itself, until the runner gives the item up`, `should ask the next connection
  or foregrounding to run a pass that stays backing off`, `should reschedule nothing after a pass
  that ended done, stopped or without a session` and `should stop the reruns of a pass when the
  lock stops the service`.
- `ErrorHandlerTest`: ported as `ErrorHandlerTests`. Android's `InternalException` (a Rust
  panic) is a `NameOnlyError` on iOS (`NaviaBinding.mapped`, `NaviaBindingFailureTests`): the
  error is named by its type, with no cause and no text.
- `LogInStringsTest`: ported as `LogInStringsTests`. The text is iOS's own (see Settings copy):
  `Tap the icon at the bottom` and then the sentence for Face ID and Touch ID.
- `WhistleRepositoryImplTest`: a redelivered accept of an active whistle flushes the queue, then
  deletes the record, even when the flush fails (`redeliveredAcceptFlushesTheQueue`,
  `redeliveredAcceptFlushFailureDeletesTheRecord`, `noFlushForDroppedAccept`). Android's
  redelivery dropped the auto reply, because its status and its reply were two writes; on iOS they
  are one transaction, so a first delivery that committed has the reply and one that did not has
  neither, which `redeliveredAcceptFindsTheAutoReply` pins.
- `ChatViewModelTest`: the three jump cases are `closing the search drops a jump to a match that
  is still waiting for its window`, `emptying the query drops a jump that is still waiting for its
  window` and `a query with no matches drops a jump that is still waiting for its window` of
  `ChatViewModelWindowTests`, whose windows now hold the match the jump waits for, so that a jump
  that was not dropped would scroll.

## Device transfer

The phone-to-phone transfer of the account: the pairing protocol, the listener and the dialler,
and the ports the transfer screens use (the screens are under Backup, Screens and wiring). The pure protocol is `NyxTransferProtocol` (NyxCore,
`Sources/NyxTransferProtocol`, tested on macOS), the sockets are `NyxDeviceTransfer` (NyxKit), and
the ports and states are `NyxDomain/DeviceTransfer`. nyx-android paths are under
`app/src/main/java/com/nyx/nyxchat`.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Pairing crypto | `data/transfer/PairingCrypto.kt` | `PairingCrypto` (X25519, HKDF-SHA256 and HMAC-SHA256 over CryptoKit; `SecretBytes` for the secrets) | Done; the vectors are `transfer_fixture.json`, which `scripts/fixtures/transfer/generate.sh` has nyx-android's own `PairingCrypto` write | PairingCryptoTest | PairingCryptoTests |
| QR payload | `data/transfer/TransferQrPayload.kt` | `TransferQrPayload` over `StrictJSONReader` | Done; the reader is hand-written and gives the verdict of the gson reader for every case of the fixture | TransferQrPayloadTest | TransferQrPayloadTests |
| Address policy | `data/transfer/AddressPolicy.kt` | `AddressPolicy` (`PrivateLan`) | Done | | TransferFramingTests, TransferQrPayloadTests |
| Framing | `data/transfer/TransferFraming.kt` | `TransferFraming` | Done | | TransferFramingTests |
| Server and client | `data/transfer/TransferServer.kt`, `TransferClient.kt` | `TransferServer`, `TransferClient`, over `TransferListener` and `TransferConnection` (Network.framework) | Done; see Platform differences, Device transfer | TransferLoopbackTest | TransferLoopbackTests, TransferBehaviourTests, ScriptedPeerTests |
| Streams | `data/transfer/TransferStreams.kt` | `TrackedOutput`, `TrackedInput` (blocking, on a thread of their own) | Done | | TransferBehaviourTests |
| Addresses | `NetworkInterface` in `data/transfer/AddressPolicy.kt` | `LocalAddresses` (`getifaddrs`, less the interfaces `NWPathMonitor` calls cellular or other) | Done | | LocalAddressesTests |
| Sessions | `data/transfer/TransferSessionsImpl.kt` | `TransferSessionsImpl` (`onStart` and `onFinished` hooks); the ports `TransferSessions`, `TransferSender`, `TransferReceiver`, `TransferLink`, `DeviceTransferState`, `DeviceTransferFailure` in `NyxDomain/DeviceTransfer` | Done; the domain types are `DeviceTransfer*`, as `TransferState` is the attachments' and `TransferFailure` is NyxAttachments' | | DeviceTransferStateTests, TransferSessionsImplTests |
| Socket hold | `data/transfer/SocketHoldImpl.kt` | `SocketHoldImpl` (NyxNetwork), over `WebSocketManager.setHeldDown(_:)`; `holdDown()` sends the owed `delivered` receipts between `setHeldDown(true)` and the close, bounded like the flush itself | Done | SocketHoldImplTest | WebSocketManagerConnectionTests, WebSocketManagerInboundPipelineTests |
| Foreground | `TransferService`, `TransferForeground` | `TransferForeground` (`NyxDomain/DeviceTransfer`), `TransferForegroundHold` (NyxData), `UIKitForegroundKeeper` (NyxAppCore); `TransferSessionsImpl`'s `onStart` and `onFinished` start and stop it | Done | | TransferForegroundHoldTests, BackupWiringTests |
| Retire, wipe and note | `domain/transfer/RetireDeviceUseCase.kt`, `data/transfer/DeviceWipeImpl.kt`, `ErasedNoticeStoreImpl.kt` | `RetireDeviceUseCase`, `DeviceWipeImpl`, `ErasedNoticeStoreImpl` | Done; the erase runs in the process | RetireDeviceUseCaseTest, DeviceWipeImplTest, ErasedNoticeStoreImplTest | RetireDeviceUseCaseTests, DeviceWipeImplTests, ErasedNoticeStoreImplTests |
| Local Network access | | `LocalNetworkAccess`, `NeighbourDialLocalNetworkAccess`; `NSLocalNetworkUsageDescription` in `App/Info.plist` and `App/InfoPlist.xcstrings` | Done, device-unverified (below) | | TransferBehaviourTests, TransferListenerTests, InfoPlistLocalizationTests |

Ported in full: `PairingCryptoTest` (its seven cases), `TransferQrPayloadTest` (its twelve) and
`TransferLoopbackTest` (its twenty-three, over 127.0.0.1 with the policy that lets loopback
through and a `TestClock` for every deadline). The cases under a different name:
`theAttemptCapIsEnforced` is `should close the 33rd attempt at once, with the right code`,
`theConcurrencyCapIsEnforced` is `should close a fifth concurrent connection at once`, and
`excludedInterfacesAreNotListened` is `should list no loopback address, and none on an excluded
interface`. `FakeTransferSessions` (in `Packages/NyxLogic/Tests/Support`) serves the transfer
screens' tests.

iOS's own cases:

- `ScriptedPeerTests` replays the wire vectors of the Kotlin code in both roles: a POSIX socket
  plays the Kotlin client against the real `TransferServer`, and the Kotlin server against the
  real `TransferClient`, so each side's bytes are compared with the ones nyx-android wrote.
- `ConnectionReaderTests`: one receive pending however many readers wait, the buffer that serves a
  later read, and the first failure that stays.
- `TransferBehaviourTests`: the idle and first-byte windows, the handshake window, the Local Network
  refusal, and the acknowledgement that is refused before the archive is handed over.
- `LocalAddressesTests`: the interface filters.
- `TransferListenerTests`: a listener bound to a LAN address refuses on loopback, and one bound to
  loopback refuses on the LAN address (skipped on a host without a private LAN address), which is
  what keeps the port off a cellular or VPN interface. The client's dial is kept off them too:
  its `NWParameters` prohibit the cellular and other interface types
  (`TransferConnection.dialParameters()`, `TransferBehaviourTests`), where Android's socket is
  bound to the interface of the address it was scanned for.

Not ported here:

- `TransferService` (Android's foreground service): iOS has no such service. `TransferForegroundHold`
  keeps the screen on and takes a background task, which `TransferSessionsImpl`'s hooks start and
  stop.
- `AppRestarterImpl`, `WipeMarkerImpl`, `OldInstallProbeImpl` (see Keys, Uninstall).
- `RestoreRecoveryImpl`: the restore's recovery is the backup's.

## Push

The wake path of nyx-android's push protocol: what the notification service
extension does with a push, in `NyxPushCore` (NyxLogic), which the extension links with `NyxL10n`
and nothing else; and the app's push side, in `NyxPush`: the
registrar, the APNs token, the switch and the local notifications. nyx-android paths are under
`app/src/main/java/com/nyx/nyxchat`.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Wake payload | `data/push/WakePayload.kt` | `WakePayload` (`Envelope`, `Sealed`, `envelope(of:)`, `kinds(of:)`, `data(of:)` for the APNs `userInfo`) | Done | WakePayloadTest | WakePayloadTests (the same vectors) |
| Device push keys | `data/push/DevicePushKeys.kt` (`DevicePushKeySlot`), `PushKeystore.kt` (its device key half), `AndroidPushKeystore.kt` | `DevicePushKeys`, `DevicePushKeySlot`, `PushKeyStore`, `PushKeyKeychain` | Done | AndroidPushKeystoreTest; the slot cases of WakePayloadTest | PushKeyKeychainTests, DevicePushKeysTests, WakePayloadTests |
| Push state | `data/push/PushState.kt` (`PushState`, `PushWakeType`), `PushStateStore.kt` | `PushState` (with `kindsShown`), `PushWakeType`, `PushStateStore` | Done | PushStateStoreTest | PushStateStoreTests |
| Wake handling | `data/push/PushWakeHandler.kt`, `NyxMessagingService.kt` | `PushWakeHandler` (`onMessage`, `onNewToken`), `WakeAlert`; `NotificationService/NotificationService.swift` | Done | PushWakeHandlerTest (all but `should post New message when FCM dropped wakes`) | PushWakeHandlerTests |
| Silent decline | An incoming call sends no `end` until its answer has gone out (`domain/call/CallManager.kt`, `endCall`); kept offers one a chat (`filedOffers`); a group ring's Decline leaves its watch running | The same: no `end` and no candidate before the answer (`CallMachine.end`, `localCandidates`), and an `end` behind an answer still on its way follows it only once the relay has settled it; `end{declined}` from an older app is still read. The offer of a ring turned down is kept, one a chat and at most 4, until that ring would have run out, for a call back that crosses it and for its mailbox link (`CallMachine.keptOfferDids`); nothing is kept while the session is not usable. A declined group ring's room watch runs on to its own end only while the session is open (`GroupRings.turnDown`) and ends where an ignored ring would. A decline is not told to the caller or to a group. The server that carries the connection may still infer it from when the phone goes offline | Both apps | | CallMachineSilentDeclineTests, CallControllerTests, GroupCallRingWatchTests, GroupRingsPushTests, ClosedAppGroupRingTests, CallScreenControlsTests |
| Wake texts | `ui/notification/SystemIncomingNotifier.kt` (`textRes`, `notifyWake`) | `WakeTexts`, `WakeContent`, `WakeDelivery` | Done | | WakeTextsTests, WakeDeliveryTests |
| Key-free extension | `KeyFreeProcessStartTest`, `PrePinInjectionGraphTest` (the FCM service on a closed KeyGate) | The extension target and the manifests | Done | | NSEKeyFreeTests |
| Registrar | `data/push/PushRegistrar.kt`, `PushControl.kt` (`PushControl`, `MediatorPushControl`) | `PushRegistrar`, `PushControl`, `MediatorPushControl` (NyxPush) | Done | PushRegistrarTest (all but `should send nothing and contact no Firebase server when Google Play services is missing`) | PushRegistrarTests, MediatorPushControlTests |
| APNs token | `data/push/PushTokens.kt`, `PushTokenClient.kt`, `FirebasePushTokenClient.kt` | `PushTokens`, `PushTokenClient`, `APNsTokenClient` (`RemoteNotificationRegistration`, `APNsTokenError`) | Done | PushTokensTest | PushTokensTests, APNsTokenClientTests |
| Switch | `data/push/BackgroundDeliveryAvailability.kt`, `BackgroundDeliverySettingRepositoryImpl.kt`, `BackgroundDeliverySwitchSignal.kt` | `BackgroundDeliveryAvailability`, `BackgroundDeliverySettingRepositoryImpl`, `BackgroundDeliverySwitchSignal` | Done | BackgroundDeliveryAvailabilityTest (the first case), BackgroundDeliverySettingRepositoryImplTest (all but two) | BackgroundDeliveryAvailabilityTests, BackgroundDeliverySettingRepositoryImplTests, BackgroundDeliverySwitchSignalTests |
| Local notifications | `ui/notification/SystemIncomingNotifier.kt` (`notifyIncoming`, `notifyWake`, `canShowMessageWakes`, `clearIncoming`, `forgetAlerts`) | `SystemIncomingNotifier` over `UserNotificationCenter`, `SystemUserNotificationCenter` (`NotificationSettingsSnapshot`, `LocalNotification`, `DeliveredNotification`) | Done | SystemIncomingNotifierTest (all but four), ClearIncomingNotificationsUseCaseTest | SystemIncomingNotifierTests, SystemUserNotificationCenterTests, ClearIncomingNotificationsUseCaseTests |
| Backup reminder notification | `ui/notification/BackupReminderNotifierImpl.kt`, `BackupReminderActivity.kt` | `BackupReminderNotifierImpl`, `UserNotificationCenter.schedule(_:)`, `ScheduledNotification` (see Storage, the backup reminder) | Done | | BackupReminderNotifierImplTests, SystemUserNotificationCenterTests |
| Notification access | `data/notification/NotificationAccessRepositoryImpl.kt` | `NotificationAccessRepositoryImpl` | Done | NotificationAccessRepositoryImplTest (all but five) | NotificationAccessRepositoryImplTests |
| Permission dialog | `ui/notification/NotificationPermissionRequester.kt`, with `MainActivity`'s permission launcher | `NotificationPermissionRequester`, which raises the dialog itself | Done | NotificationPermissionRequesterTest | NotificationPermissionRequesterTests |
| Channels | `ui/notification/NotificationChannelRegistry.kt` (`NotificationChannelSpec`) | None: iOS has no notification channels; each kind's thread identifier groups its notification | No counterpart | NotificationChannelRegistryTest | |
| Wiring and taps | `data/push/di/PushModule.kt`, `di/NotificationModule.kt`, `ui/notification/NotificationIntents.kt`, `NotificationRouteHandler.kt`, `MainActivity`'s tap routes | The app delegate's token callbacks, `UIApplication` as the registration, the notification centre's delegate and the tap routes, in NyxAppCore (`NyxAppDelegate`, `NotificationRouteHandler`, `AppContainer`; see Composition root) | Done but the cases below | NoFirebaseBeforePinTest, WakeNotifierCallersTest, IncomingNotifierCallersTest, NotificationIntentsTest, NotificationRouteHandlerTest, NotificationTapNavigationTest | NoFirebaseBeforePinTests, WakeNotifierCallersTests, IncomingNotifierCallersTests, NotificationIntentsTests, NotificationRouteHandlerTests, NotificationTapNavigationTests |

`NotificationKind` is the domain's; NyxPushCore depends
on NyxDomain for it.

The push side's tests run over fakes of the platform: `FakeUserNotificationCenter` stands for
`UNUserNotificationCenter`, which a test bundle cannot use, and keeps what is on screen as
Robolectric's shadow `NotificationManager` does; `FakeRemoteNotificationRegistration` stands for
`UIApplication`; `RecordingTokenClient` and `FakePushControl` are Android's fakes of the same name,
the token client recording `delete` and `fetch` and saying whether the install is registered. It
keeps the install's token across a deletion, as APNs does more often than not; the cases ported
from Android that need FCM's new token after a replacement set `rotates`.
`InMemoryPushKeyStore` (NyxTestSupport) is `JcaPushKeystore`, the JVM test keystore, without the
push state key, shared by the push core's tests and the push side's. Where Android runs the test
scheduler until idle, the tests wait for the syncs the switch launched
(`PushRegistrar.waitForLaunchedSyncs()`), for the notifier's queue (`SystemIncomingNotifier.idle()`)
or for an observable count; the turns of the switch and the grants are counted by the signal and
the requester (`signalCount`, `grantCount`), since a stream that keeps one element merges them.

Not ported, by name:
- `PushRegistrarTest`'s `should send nothing and contact no Firebase server when Google Play
  services is missing`: APNs needs no Play services. "should send nothing and contact no APNs while
  background delivery is unavailable" pins what an unavailable availability stops.
- `BackgroundDeliveryAvailabilityTest`'s `should be unavailable when the build has no Firebase
  configuration` and `should be unavailable when Google Play services is not usable`, and
  `BackgroundDeliverySettingRepositoryImplTest`'s `should be unavailable in a build without a
  Firebase configuration` and `should read the off marker of an earlier build as off`: iOS has no
  Firebase, no Play services and no earlier build that wrote the marker.
  `should be unavailable without Google Play services` is ported over an availability made
  unavailable.
- `SystemIncomingNotifierTest`'s `should post every kind on the messages channel` (no channels),
  `should open the chat list through MainActivity with the routing token` and `should open the
  list that shows each kind` (the tap's routes are NyxAppCore's `NotificationRouteHandler`, which
  reads the kind each notification names, pinned here and in `NotificationIntentsTests`), and `should post the text in the language the platform gives the app from
  API 33` (iOS has one way to pick the app's language; `should post the text in the language
  picked in Nyx` is ported).
- `NotificationAccessRepositoryImplTest`'s `should need no request below API 33` and its four
  full-screen intent cases: iOS has no API level below its runtime permission and no full-screen
  intents ("should never report a blocked full-screen intent").
- `NotificationChannelRegistryTest`: no counterpart (Channels above).
- `NoFirebaseBeforePinTest`'s cases of Firebase itself: `the app names Firebase in
  FirebasePushTokenClient and the push service only`, `the push service names FCM's service and
  message types and nothing else of Firebase` and its two Firebase process start cases (APNs needs
  no SDK, and the system fetches no token until the app registers); `a PIN asks Firebase for
  nothing while no connection lists push-1` and `the first connection after a PIN that lists
  push-1 is what replaces the token, inside the session`, which `PushRegistrarTests` ("should send
  nothing and contact no APNs on a connection without push-1") and
  `WebSocketInitializerPushRegistrationTests` pin over the registrar. Its two scans of the token
  path, `only the files of the install's token reset name the push token path` and `outside the
  push packages only the logout's removal, a connection's sync and the Settings switch name the
  token path`, are one on iOS, `only the files of the push token path name it`: the app has no
  token reset of its own, and the Settings switch reaches the registrar through the socket's
  initializer. `WakeNotifierCallersTest`'s `only the wake handler posts a wake` is `nothing but the
  port and its implementation posts a wake`, as the extension shows a wake's alert itself.
- `NotificationIntentsTest`'s cases of the token, the `PendingIntent` and the intent:
  `should still route a tap once MainActivity has cleaned its intent`, `should give each route a
  PendingIntent of its own`, `should start MainActivity directly with an explicit immutable
  intent`, `should hand the tap to the running MainActivity`, `should treat routing extras without
  a token as a plain launch`, `should open an old notification from before a process death as a
  plain launch`, `should route nothing before this process created a notification intent` and
  `should mint the token once per process`; and `NotificationRouteHandlerTest`'s `should leave
  navigation alone for a tap on a notification from before a process death`. The system hands the
  app's delegate the taps on its own notifications only, so the kind alone routes (see Platform
  differences, Notification taps). `should treat a token of the wrong type as a plain launch` and
  `should treat the right token with an unknown route as a plain launch` are ported over the kind:
  a kind of the wrong type, and an unknown kind. `should treat a forged backup route on the
  exported launcher as a plain launch` is ported over `userInfo` (`NotificationRoute.of` answers
  nothing for a route, a kind or a category that names Create backup; the reminder's tap is the
  category's, `BackupReminderTapTests`).
- `PlayServicesNotificationDelegateTest`, and `PlayServicesNotificationDelegate` and
  `FirebasePushTokenClient` themselves: Firebase's.

## Data

The repositories of the data layer, in NyxData (NyxKit): each conforms to the NyxDomain protocol
of its name, over the stores of NyxPersistence, the encrypted preferences of NyxSecurity
(`SecurePreferences`, Android's `UserPreferences`) and NyxL10n's localizer. Beside them sit the
socket repository, the routing repository, the attribute reader and the inbound journal's
adapter of the mediator transport (`Sources/NyxData/WebSocket`,
`Sources/NyxData/MediatorRouting` and `Sources/NyxData/InboxJournal`), which also see the
network and Navia; the attribute reader and the adapter conform to NyxNetwork's ports. nyx-android
paths are under `app/src/main/java/com/nyx/nyxchat`.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| User | `data/repository/UserRepositoryImpl.kt` | `UserRepositoryImpl` (the name and avatar are the account's, IA11) | Done | UserRepositoryImplTest | UserRepositoryImplTests (the mock's writes as the Keychain item's writes, and the account's rows; the lock screen's profile and the closed database) |
| Onboarding | `data/repository/OnboardingRepositoryImpl.kt` | `OnboardingRepositoryImpl` | Done | | OnboardingRepositoryImplTests |
| Language | `data/repository/LanguageRepositoryImpl.kt`, `data/localization/LocaleManager.kt`, `LocaleManagerInterface.kt` | `LanguageRepositoryImpl`, `UnsupportedLanguageError`, `LocaleManager`, `LocaleManaging` | Done | LanguageRepositoryImplTest | LanguageRepositoryImplTests, LocaleManagerTests |
| Contacts | `data/repository/ContactRepositoryImpl.kt` | `ContactRepositoryImpl`, `ContactNotFoundError`; NyxDomain's `KotlinText` and `CodeUnitKey` for Kotlin's string rules | Done | ContactRepositoryImplTest | ContactRepositoryImplTests (over a real database), KotlinTextTests (in NyxDomainTests) |
| Recent contacts | `data/repository/RecentContactsRepositoryImpl.kt` | `RecentContactsRepositoryImpl`, `NegativeLimitError` | Done | | RecentContactsRepositoryImplTests |
| Auto-download settings | `data/repository/AutoDownloadSettingsRepositoryImpl.kt`, `data/local/preferences/AutoDownloadPreferences.kt` | `AutoDownloadSettingsRepositoryImpl`, `AutoDownloadPreferences`, `UserAutoDownloadPreferences` | Done | AutoDownloadSettingsRepositoryImplTest | AutoDownloadSettingsRepositoryImplTests |
| Link preview fetch (nyx-android's whistles protocol) | `data/linkpreview/LinkPreviewFetcher.kt`, `GuardedDns.kt`, `HeadTagScanner.kt`, and `LinkUrlPolicy` in `LinkPreviewFetcher.kt`, `data/repository/LinkPreviewSettingRepositoryImpl.kt`; OkHttp and `HttpUrl` | `LinkPreviewFetcher` (`production(thumbnailer:)`), `GuardedDns` (a `HostResolver` over `SystemHostResolver` that refuses private, loopback, link-local, CGNAT, multicast, NAT64 local-use and IPv4-mapped addresses), `HeadTagScanner`, `LinkUrlPolicy`, `LinkURL` (the part of `HttpUrl` the policy and the redirects need), `LinkTransport` (the injectable seam), `NetworkLinkTransport` and `LinkHTTP1` (see Platform differences, Link previews), `LinkPreviewSettingRepositoryImpl` over the encrypted preferences of the auto-download settings (`link_previews_enabled`, which a device wipe clears), in `NyxData/LinkPreview`. The fetcher resolves each hop itself, vets every address, connects to a vetted address only, follows at most 3 redirects and vets each hop, reads at most 512 KiB of a page and 2 MiB of a picture, sends no cookie, referer or credential, and logs no URL or title | Done | GuardedDnsTest, HeadTagScannerTest, LinkUrlPolicyTest, LinkPreviewFetcherTest | GuardedDnsTests, HeadTagScannerTests, LinkUrlPolicyTests, LinkURLTests, LinkHTTP1Tests, FramedLinkBodyTests, MediaTypeTests, NetworkLinkTransportTests, LinkPreviewFetcherTests, LinkPreviewFetcherWiringTests, LinkPreviewSettingRepositoryImplTests, LinkPreviewSettingWipeTests |
| Letter avatars | `data/avatar/repository/AvatarRepositoryImpl.kt` | `AvatarRepositoryImpl`, `LeastRecentlyUsedCache` | Done | AvatarRepositoryImplTest | AvatarRepositoryImplTests |
| Socket repository | `data/repository/WebSocketRepositoryImpl.kt` | `WebSocketRepositoryImpl`, the domain's `WebSocketRepository` over `WebSocketManager` (through the internal `WebSocketManaging` its tests fake) | Done; built by NyxAppCore's `AppContainer` (`webSocketRepository`) (see Composition root) | WebSocketRepositoryImplTest | WebSocketRepositoryImplTests |
| Device epoch | `data/repository/DeviceEpochRepositoryImpl.kt` (`device_epoch` of `UserPreferences`) | `DeviceEpochRepositoryImpl` (`Sources/NyxData/WebSocket`), the domain's `DeviceEpochRepository`, over `SecurePreferences`; `get()` and `set(_:)` throw, where Android's preferences do not | Done; built by NyxAppCore's `AppContainer` (`deviceEpochRepository`). Nothing sets it on iOS until restore and transfer land, so no AUTH carries an epoch | | SupersededAndEpochRepositoryTests |
| Account superseded | `data/repository/AccountSupersededRepositoryImpl.kt` (`account_superseded` of `UserPreferences`), `domain/transfer/usecase/ObserveAccountSupersededUseCase.kt` | `AccountSupersededRepositoryImpl` (`Sources/NyxData/WebSocket`), the domain's `AccountSupersededRepository` (`isSuperseded`, `observeIsSuperseded()`, `markSuperseded()`), and `ObserveAccountSupersededUseCase`; the flag is read on the first access that can read it | Done; built by NyxAppCore's `AppContainer` (`accountSupersededRepository`) and read by the socket manager. The screen that blocks a superseded phone (`SupersededScreen`, `SupersededViewModel`) is the transfer's and is not ported | | SupersededAndEpochRepositoryTests |
| Mediator endpoint | `data/repository/MediatorEndpointRepositoryImpl.kt`, `domain/invite/usecase/GetMediatorServiceEndpointUseCase.kt` | `MediatorEndpointRepositoryImpl` (`Sources/NyxData/Invite`), the domain's `MediatorEndpointRepository`, over `MediatorOriginConfig`, and `GetMediatorServiceEndpointUseCase` | Done; built by NyxAppCore's `AppContainer` (`mediatorEndpointRepository`), handed to the QR scan's view model and, as the origin, to the group, whistle and invite repositories | MediatorEndpointRepositoryImplTest, GetMediatorServiceEndpointUseCaseTest | MediatorEndpointRepositoryImplTests, GetMediatorServiceEndpointUseCaseTests (in InviteMessageUseCasesTests) |
| Routing repository | `data/repository/MediatorRoutingRepositoryImpl.kt` | `MediatorRoutingRepositoryImpl`, the domain's `MediatorRoutingRepository` over `ConversationStore`, `GroupMemberStore` and the writer (`MediatorAdvertising`) | Done; built by NyxAppCore's `SessionContainer` (`mediatorRoutingRepository`) over the database the session opened (see Composition root) | MediatorRoutingRepositoryImplTest | MediatorRoutingRepositoryImplTests |
| Attribute reader | `data/repository/ReceiveDidAttributesReader.kt` | `ReceiveDidAttributesReader`, NyxNetwork's `ReceiveDidAttributesReading` over `ConversationStore` and `GroupMemberStore` | Done | ReceiveDidAttributesReaderTest | ReceiveDidAttributesReaderTests |
| Ratchet service | `data/ratchet/RatchetService.kt`, `RatchetSealer.kt`, `RatchetInitSender.kt`, `RatchetSessionsImpl.kt`, `RatchetPeerDirectory.kt`, `RoomRatchetPeerDirectory.kt`, `domain/ratchet/RatchetSessions.kt` | `RatchetService` (sessions sealed in the database, every call one transaction; `receive` decrypts inside the inbox journal's admit transaction, so a journaled frame is never decrypted again; the init rate limit, the held inits, the pinned identity key, the owed hello and resend), `RatchetSealer`, `RatchetInitSender`, `RatchetSessionsImpl` (the connect sweep, the session-ready stream, the restore announcement, the resend interval), `RatchetPeerDirectory`, `RatchetPair` (in NyxDomain), `RatchetSessions` (NyxDomain's port) | Done; the restore hook sends `init {restored}` and a silent init from a pinned DID is accepted; groups are capped at 100 members. A resend of history goes to a pair at most once in ten minutes (`AppConstants.Ratchet.resendMinInterval`, the last one kept in memory per pair, one pair served at a time): an `init` that asks for another sooner is answered with its hello, its resend stays owed, and one wait per pair, in the life of the connection, serves it when the ten minutes are up, so a flood of `init`s costs one hello each and one resend. A connection that ends first leaves it to the next connect's sweep. After the resend the peer is owed the chat's timer (see Disappearing messages). The `have_until` of an `init {restored}` is the reach of the archive that was restored, recorded once (see Restored history), and `StoreRatchetPeerDirectory.haveUntil()` throws when it cannot be read | RatchetServiceTest, RatchetSealerTest | RatchetServiceTests, RatchetSealerTests, RatchetSessionsImplTests, StoreRatchetPeerDirectoryTests |
| Message outbox, ratchet | `data/repository/MessageRepositoryImpl.kt` (`flushAwaitingSession`, `resendUndelivered`, `pairsAwaitingSession`, the stale sweep's skip) | `MessageRepositoryImpl`: a message to a pair with no session stays `SENDING`, a group copy waits as `AWAITING_SESSION`, the session's arrival sends what waited, and a lost session's peer is sent again what it has not confirmed under the same ids, at most 500 of the last 30 days. What is not delivered (`SENT`) is owed whatever it was composed at, within the window; what is (`DELIVERED`, `READ`) only when it is newer than the peer's `have_until`, and with no `have_until` never. A group peer's copies are bounded the same way (a `READ` copy does not exist), from the status the row holds. A message that was deleted is never resent, nor a consumed view-once one. A resend of history carries the message's own time (`sent_at`, in direct, attachment and group envelopes; an outbox replay and a first send leave it out) | Done | MessageRepositoryImplOutboxTest, MessageRepositoryImplRecipientDeliveryTest, MessageDaoTest | MessageRepositoryImplRatchetTests, MessageRepositoryImplRecipientDeliveryTests, MessageStoreResendTests |
| Restored history | `data/backup/RestoredHistory.kt`, with `UserRestoredHistory` (`restored_have_until` of `UserPreferences`) | `RestoredHistory` (NyxDomain), `UserRestoredHistory` (`Sources/NyxData/Ratchet`) over `SecurePreferences`; `get()`, `set(_:)` and `clear()` throw, where Android's preferences do not, and an unreadable value is an error, never nil | Done; built by NyxAppCore's `AppContainer` (`restoredHistory`), read by `StoreRatchetPeerDirectory` and written and cleared by `BackupImporter`. It lives in the user's Keychain item, which the device wipe and a logout empty | | UserRestoredHistoryTests, StoreRatchetPeerDirectoryTests, BackupArchiveTests, BackupWiringTests, InstallResetTests |
| Group cap | `data/repository/GroupRepositoryImpl.kt` (`AppConstants.Group.MAX_MEMBERS`) | `GroupRepositoryImpl`: an invite is refused at 100 members, an accept past it is rejected, a roster adds members only up to the cap; the session with a member is started at the accept and dropped at a removal or a leave | Done | GroupRepositoryImplMembersTest, GroupRepositoryImplRemoveTest | GroupRepositoryImplCapTests, GroupRepositoryImplRemoveTests, GroupRepositoryImplAdvertiseTests |
| Refused accept | `data/repository/GroupOutgoingInvites.kt` (`queueRefusal`), `GroupLeave.kt` (`ourDidWhereNeverTakenIn`), `GroupOutboxDelivery.kt` (`deliverQueuedLeave`) | `GroupRepositoryImpl`: the creator answers with a removal of the accepter, anybody else with `navia/1.0/group-refused`, to the accepter alone and in a frame of its own, which a 1.0.x app drops. The accepter closes the group and records `NOT_TAKEN_IN` (a removal to the user, barring no later invite) only when the sender is who invited it, the invite named somebody else as the creator, it holds no row for that creator and it knows no other member; a `group-leave` never closes a group on us. Taking the contact in drops a refusal still queued to them. A queued leave row goes out by its DID's ended membership: none, `group-refused`; `queued_at` other than `ended_at`, a `group-leave` alone (a late accept); equal, a member's leave, which shares an envelope | Done | GroupRepositoryImplRefusedAcceptTest | GroupRepositoryImplRefusedAcceptTests, BackupArchiveTests |
| Inbound journal | `data/local/database/dao/InboxJournalDao.kt`, as `data/websocket/WebSocketManager.kt` calls it | `InboxJournalRecorder`, NyxNetwork's `InboxJournaling` over `InboxJournalStore` | Done | InboxJournalDaoTest, WebSocketManagerInboxJournalTest | InboxJournalRecorderTests, InboundJournalKillTests |
| Directory cache | `data/directory/OrgDirectoryCache.kt` (`CachedDirectory`) | `OrgDirectoryCache` (`Sources/NyxData/Directory`), `CachedDirectory`, through the internal `DirectoryCaching` the repository's tests fake | Done; built by NyxAppCore's `AppContainer` with the directory repository (`orgDirectoryRepository`), over the build's mediator origin (see Composition root) | OrgDirectoryCacheTest | OrgDirectoryCacheTests |
| Directory fetch | `data/directory/OrgDirectoryDataSource.kt` (`DirectoryFetch`) | `OrgDirectoryDataSource` over a `DirectoryTransport` (Tor, see Whistle links), `DirectoryFetch`, through the internal `DirectoryFetching` the repository's tests fake | Done; built by NyxAppCore's `AppContainer` with the directory repository (`orgDirectoryRepository`), over the build's mediator origin (see Composition root) | OrgDirectoryDataSourceTest | OrgDirectoryDataSourceTests |
| Directory repository | `data/repository/OrgDirectoryRepositoryImpl.kt` | `OrgDirectoryRepositoryImpl`, the domain's `OrgDirectoryRepository` over the fetch, the cache and the version floor in `SecurePreferences` | Done; built by NyxAppCore's `AppContainer` (`orgDirectoryRepository`) (see Composition root) | OrgDirectoryRepositoryImplTest | OrgDirectoryRepositoryImplTests |
| Whistle repository | `data/repository/WhistleRepositoryImpl.kt` | `WhistleRepositoryImpl` (`Sources/NyxData/Whistle`), the domain's `WhistleRepository` over `ConversationStore`, `MessageStore`, `GroupMemberStore`, Navia's secure store (`NaviaRepository`), `WebSocketRepository`, `MessageRepository`, `UserRepository`, `OrgDirectoryRepository`, `WhistleAttachmentsRepository`, `MediatorDidRepository` (the server DID a thread DID may not name) and the advertise writer (`MediatorAdvertising`), and the database's `DatabaseTransactionRunner`; its nonces from NyxSecurity's `SecureRandom` | Done, protocol 2.0 (the open without text, the accept from the opener DID naming the thread DID, the close from the opener DID, the queue flushed through `MessageRepository.flushWhistleQueue`); built by NyxAppCore's `SessionContainer` (`whistleRepository`) over the database the session opened (see Composition root) | WhistleRepositoryImplTest (but `should mint the whistle DID with the configured mediator origin as its service endpoint`, `should open nothing when the mediator origin is not configured`, `should stamp the auto reply with the time the mediator took the accept` and `should stamp the close note with the time the mediator took the close`; see Test audit, Not ported in the whistle 2.0 port) | WhistleRepositoryImplTests (case for case, over a real database, and iOS's own cases of the transactions; see Directory and whistle repositories below) |
| Advertise end to end | `MediatorAuthAdvertiser`, `ReadvertiseReceiveDidsUseCase`, `MediatorRoutingRepositoryImpl` and `ReceiveDidAttributesReader` together | The same types over a real database and control plane | Done | ReadvertiseClosingAndWakeTest | WhistleAdvertiseRegressionTests, ReadvertiseClosingAndWakeTests |
| Message repository | `data/repository/MessageRepositoryImpl.kt` | `MessageRepositoryImpl` (`Sources/NyxData/Message`), the domain's `MessageRepository` and `AttachmentDispatch` over `MessageStore`, `ConversationStore`, the group, contact and peer feature stores, Navia (through the internal `MessageNavia` its tests fake), `WebSocketRepository`, `GroupRepository` and the advertise writer (`MediatorAdvertising`); `MessageNotEditableError` | Done; its attachment half goes through NyxDomain's `OutgoingAttachments` (see Domain, Attachment seam), which NyxAttachments' `RoomOutgoingAttachments` implements; built by NyxAppCore's `SessionContainer` (`messageRepository`) over the database the session opened (see Composition root) | MessageRepositoryImplConversationTest, MessageRepositoryImplGroupFanOutTest, MessageRepositoryImplHintTest, MessageRepositoryImplIncomingTest, MessageRepositoryImplOutboxTest, MessageRepositoryImplReceiptRaceTest, MessageRepositoryImplReceiptTest, MessageRepositoryImplRecipientDeliveryTest, MessageRepositoryImplSendOrderTest, MessageRepositoryImplWhistleTest (with `RecipientRowStubs`), MessageRepositoryImplAttachmentTest | MessageRepositoryImplConversationTests, MessageRepositoryImplGroupFanOutTests, MessageRepositoryImplHintTests, MessageRepositoryImplIncomingTests, MessageRepositoryImplOutboxTests, MessageRepositoryImplReceiptRaceTests, MessageRepositoryImplReceiptTests, MessageRepositoryImplRecipientDeliveryTests, MessageRepositoryImplSendOrderTests, MessageRepositoryImplWhistleTests, MessageRepositoryImplAttachmentTests (each case for case, over a real database; see Message repository below) |
| Groups | `data/repository/GroupRepositoryImpl.kt`, `AppConstants.Group.MAX_PENDING_REMOVALS_PER_MEMBER` and `MAX_PENDING_REMOVALS_FROM_NON_MEMBERS` | `GroupRepositoryImpl` (`Sources/NyxData/Group`), the domain's `GroupRepository` over the group stores, `ConversationStore`, `MessageStore`, `NaviaManager` (through the internal `GroupNaviaManaging` its tests fake), `NaviaRepository`, `WebSocketRepository`, `UserRepository`, the advertise writer (`MediatorAdvertising`); `AppConstants.Group.maxPendingRemovalsPerMember` and `maxPendingRemovalsFromNonMembers` | Done; built by NyxAppCore's `SessionContainer` (`groupRepository`) over the database the session opened (see Composition root) | GroupRepositoryImplAdvertiseTest, GroupRepositoryImplCancellationTest, GroupRepositoryImplDuplicateInviteTest, GroupRepositoryImplEndedKeysTest, GroupRepositoryImplHintTest, GroupRepositoryImplInviterTest, GroupRepositoryImplKnownMemberAcceptTest, GroupRepositoryImplLeaveTest, GroupRepositoryImplMembersTest, GroupRepositoryImplOwnLeaveTest, GroupRepositoryImplReinviteTest, GroupRepositoryImplRemoveTest, GroupRepositoryImplRosterOutboxTest, GroupRepositoryImplTwoGroupsTest | GroupRepositoryImplAdvertiseTests, GroupRepositoryImplCancellationTests, GroupRepositoryImplDuplicateInviteTests, GroupRepositoryImplEndedKeysTests, GroupRepositoryImplHintTests, GroupRepositoryImplInviterTests, GroupRepositoryImplKnownMemberAcceptTests, GroupRepositoryImplLeaveTests, GroupRepositoryImplMembersTests, GroupRepositoryImplOwnLeaveTests, GroupRepositoryImplReinviteTests, GroupRepositoryImplRemoveTests, GroupRepositoryImplRosterOutboxTests, GroupRepositoryImplTwoGroupsTests, GroupRepositoryImplUnstoredDidTests (iOS-only: Platform differences, Group DID of a failed create or accept) |
| Invite repository | `data/repository/InviteRepositoryImpl.kt` | `InviteRepositoryImpl` (`Sources/NyxData/Invite`), the domain's `InviteRepository` over `NaviaRepository`, `NaviaManager`'s `IfOpen` operations (through the internal `InviteNavia` its tests fake), `WebSocketRepository`, the advertise writer (`MediatorAdvertising`), `SecurePreferences` (the server DID), the message, user and contact repositories; NyxSecurity's `SecureRandom` for the nonce; NyxNavia's `NaviaManager.isMissingEntry(_:)` and the module's own `failureMessage(of:)` for Android's reading of a `DidCommException` | Done; built by NyxAppCore's `SessionContainer` (`inviteRepository`) over the database the session opened (see Composition root) | InviteRepositoryImplTest, InviteAcceptMessageOrderingTest | InviteRepositoryImplTests, InviteAcceptMessageOrderingTests (each case for case; see Invite repository and QR codes below; and iOS's own cases), NaviaManagerErrorReadingTests (in NyxNaviaTests) |
| QR scanning | `data/repository/QrScanRepositoryImpl.kt` | `QrScanRepositoryImpl` (`Sources/NyxData/Qr`), the domain's `QrScanRepository` over AVFoundation's camera authorization and devices | Done; the camera itself is the scanning screen's, as on Android | QrScanRepositoryImplTest | QrScanRepositoryImplTests |
| QR codes | `data/qr/QrCodeGenerator.kt` | `QrCodeGenerator`, the domain's `QrCodeRenderer` over Core Image's `CIQRCodeGenerator` | Done but `generateQrCodeForDarkTheme` and the colour parameters (see QR codes below) | | QrCodeGeneratorTests |
| Outgoing attachments | `data/repository/OutgoingAttachmentRepositoryImpl.kt` | `OutgoingAttachmentRepositoryImpl` (`Sources/NyxData/Attachments`), the domain's `OutgoingAttachmentRepository` over `MessageStore`, `ConversationStore`, `AttachmentStore` and NyxAttachments' `AttachmentSources`; a voice note's item from NyxAttachments' `VoiceDraft` | Done; built by NyxAppCore's `SessionContainer` (`outgoingAttachmentRepository`) over the database the session opened (see Composition root) | OutgoingAttachmentRepositoryImplTest | OutgoingAttachmentRepositoryImplTests (case for case, over a real database; see Attachment repositories below; and iOS's own cases) |
| Incoming attachments | `data/repository/IncomingAttachmentRepositoryImpl.kt` | `IncomingAttachmentRepositoryImpl`, the domain's `IncomingAttachmentRepository` over `MessageStore`, `ConversationStore`, `AttachmentStore`, NyxProtocol's `AttachmentDescriptorCodec`, and NyxAttachments' `WhistleBlobDeletes`, built on the first item a report moves to fetched | Done; built by NyxAppCore's `SessionContainer` (`incomingAttachmentRepository`) over the database the session opened (see Composition root) | IncomingAttachmentRepositoryImplTest | IncomingAttachmentRepositoryImplTests (case for case, over a real database; and iOS's own case) |
| Whistle attachments | `data/repository/WhistleAttachmentsRepositoryImpl.kt` | `WhistleAttachmentsRepositoryImpl`, the domain's `WhistleAttachmentsRepository` over `WhistleFeaturesStore`, `AttachmentStore`, `ConversationStore` and NyxProtocol's `PeerFeaturesCodec` | Done; built by NyxAppCore's `SessionContainer` (`whistleAttachmentsRepository`) over the database the session opened (see Composition root) | WhistleAttachmentsRepositoryImplTest | WhistleAttachmentsRepositoryImplTests (case for case, over a real database) |

The ported tests run over the real stores, on an encrypted database of their own, and over real
`SecurePreferences` on an in-memory Keychain (`PreferencesKeychain`), where Android's mock the
DAOs and `UserPreferences`: a write a mock verifies is a write of the Keychain item, read back by
the keys it changed, and a row a mock captures is read back from its table. A backfill that cannot
run reads its conversations from a database that is closed. Names, ids, DIDs and language codes
compare, group, match, sort and key by their UTF-16 code units, as Kotlin's `String` does
(NyxDomain's `KotlinText` and `CodeUnitKey`, NyxProtocol's `AndroidText`). The repositories log counts and type names, never a
name, an id, a DID or a code that is not one of the app's.

The advertise writer is NyxNetwork's (see Network) and the re-advertise pass NyxDomain's (see
Domain); the transport's types here are the ones that need the stores, which NyxNetwork cannot
see.

Every Android case of the transport's tests is ported under its name. Cases ported another way:

- `MediatorRoutingRepositoryImplTest` and `ReceiveDidAttributesReaderTest`: Android mocks
  `ConversationDao` and `GroupMemberDao`; here the rows sit in a real SQLCipher database
  (`TestDatabase`), read by the real stores, so a case that verifies a DAO call checks what the call
  answers instead: `should read direct conversations only and leave whistles to the whistle
  repository` stores a whistle and a group that carry our DID and checks that neither is listed.
  `getConversationsByType` answers the most recent row first, so each case stamps its rows in the
  order it expects them. The reader's port adds the ACTIVE row read first and the code-unit
  comparison of our DID; the adapter has no Android test.
- `WebSocketRepositoryImplTest`: the wait runs on a `TestClock` over a fake manager whose
  `isConnected` the test sets, where Android drives a `MutableStateFlow` on the test scheduler. The
  port adds the wait's log lines, the calls handed on as they are, and a repository over a real
  `WebSocketManager` that never connected.
- `WhistleAdvertiseRegressionTests` and `ReadvertiseClosingAndWakeTests` (Android has only the
  second): the control plane is real,
  over `FakeMediator`, which ACKs each control frame as it is written, as Android stubs
  `packMessageIfOpen` and `sendOnConnection`. The whistle matrix adds every conversation status
  and the three requests a whistle DID is advertised with. `ReadvertiseClosingAndWakeTest` turns
  the real `BackgroundDeliverySettingRepositoryImpl` through the real `PushRegistrar` of NyxPush,
  as Android does, over a push state in a temporary folder and a registrar control channel that
  lists no `push/1`. Where Android runs the
  test scheduler until idle, the cue cases wait until the frames are written, or until the pass has
  asked the connection for `push/1` (`CountingRoutingRepository`).

Directory and whistle repositories: `OrgDirectoryCache`, `OrgDirectoryDataSource`,
`OrgDirectoryRepositoryImpl` and `WhistleRepositoryImpl` are ported member by member. The cache
keeps Android's two files, `directory.json` (the signed bytes) and `directory.meta.json` (the
`ETag` and the time of the fetch), each written to a `.tmp` file and renamed into place, and
verifies the document again on every load. The pending whistles live in Navia's store under
`pending_whistles`, with their index under `__pending_index`, in the JSON Android writes, so a
record reads the same on either platform; their times are read with NyxProtocol's
`JSONObject.optLong`, which reads a number or a numeric text as org.json does.

Every case of the four Android test classes is ported under its name but one, renamed for what it
checks here (see Platform differences, Whistle results). Cases ported another way:

- `OrgDirectoryDataSourceTest`: Android serves its documents from an HTTP `MockWebServer` to a
  plain `OkHttpClient` behind its `LocalDirectoryTransport`; here NyxTestSupport's
  `LoopbackHTTPServer` serves them over TLS, under a certificate made for the run (`TestTls`) that
  the session of NyxTestSupport's `LocalDirectoryTransport` trusts as its only anchor. Both moved
  to NyxTestSupport from NyxAttachmentsTests, whose blob client tests take them from there.
- `OrgDirectoryCacheTest`: the files sit in a temporary folder of their own, as Android's
  `TemporaryFolder`; the iOS cases read the protection the folder and each file are made with
  through NyxTestSupport's `RecordingFileManager`, which the attachment file store, Navia store
  and database location tests now take in place of their own copies. The cache writes each file
  with `FileManager.createFile(atPath:contents:attributes:)`, the protection in its attributes, so
  the recording file manager sees the class each file asks for, which the simulator does not
  report.
- `OrgDirectoryRepositoryImplTest`: Android mocks the data source, the cache and
  `UserPreferences`; here the data source and the cache are fakes of the internal
  `DirectoryFetching` and `DirectoryCaching` (`FakeDirectoryFetching`, `FakeDirectoryCaching`), and
  the floor is a real `SecurePreferences` on an in-memory Keychain (`PreferencesKeychain`), read
  back by its key. The throttle runs on a `ManualClock`, where Android stamps the cache with
  `System.currentTimeMillis()`.
- `WhistleRepositoryImplTest`: Android mocks the DAOs and verifies their calls; here the rows sit
  in a real SQLCipher database (`TestDatabase`), so a case that verifies an update never
  happened checks that the conversation row is still the one it wrote, and a stored message is
  read back from its table. Navia's secure store is a map behind `FakeNaviaRepository`'s stubs,
  every write succeeding as Android's stubs do, and the faked message repository's
  `createConversation` writes the row as the real one does. `should keep a newly stored nonce when
  a sweep runs at the same time` parks the first index read on a gate, its value taken before it
  waits, as `SuspendingNaviaStore` does, and checks with a bounded wait that the open has not
  stored its record while the sweep holds the index. The sweep cases date their records on a
  `ManualClock`.
- The whistle 2.0 cases of `WhistleRepositoryImplTest` (the open without text, the accept from the
  opener DID, the queue, the close from the opener DID) are ported under their names, over the same
  database. Four are left out because the streams they belong to are not ported: the two of the
  configured mediator origin (`MediatorOriginConfig`, which iOS keeps as the constant
  `WhistleRepositoryImpl.serviceEndpoint`) and the two of `received_at` (the mediator's received
  time, which the inbound pipeline here does not read). `no log line of a failed open send carries
  a DID, the failure's text or a throwable` is `no log line of a failed open send carries more of
  a DID than its prefix`: `NyxLog` writes the failure's type and its sanitized text, which keeps
  the first 12 characters of a DID, and never a throwable. The iOS-only cases of the transactions are under Platform differences, Whistle
  handshake transactions.
- `MessageRepositoryImplWhistleTest`: the queue cases are ported under their names, with the
  row's statuses read back from the database, and the claim race of `should send a queued row once
  when the flush races an outbox claim of it` held at a gate on the first pack
  (`FakeMessageNavia.hold`) instead of Mockito's `doSuspendableAnswer` at the claim.

Message repository: `MessageRepositoryImpl` is ported member by member. Its attachment half is behind NyxDomain's
`OutgoingAttachments` (Android's `data/attachments/transfer/OutgoingAttachments.kt`), which
NyxAttachments' `RoomOutgoingAttachments` implements; the composition root (`SessionContainer`)
hands the repository the real one. `MessageRepositoryImplAttachmentTests` builds it over the real
`RoomOutgoingAttachments`, and every other class over NyxTestSupport's `FakeOutgoingAttachments`,
whose defaults answer as a message without attachment items does. `getConversations()` maps the
conversation stream with `mapStreamAsync`, `mapStream` for a transform that suspends, as
`Flow.map`'s may.

Every case of the eleven Android test classes is ported under its name, over the real stores on a
SQLCipher database of its own (`TestDatabase`), with NyxTestSupport's
`FakeWebSocketRepository`, `FakeGroupRepository` and `FakeOutgoingAttachments`, a fake Navia
(`FakeMessageNavia`). Cases ported
another way:

- Android mocks the DAOs and verifies their calls; here a call shows in the rows it changes, and
  a call that must not happen in the SQL write log a test installs (`TestDatabase.logWrites()`,
  triggers that record each insert, status move, delete and activity write). A DAO that throws is
  a trigger that aborts the write (`TestDatabase.failWrites`), and a write inside the transaction
  is shown by a later write of the same transaction failing and the whole operation rolling back
  (`MessageRepositoryImplConversationTests`), where Android reads the transaction depth at the
  write; `RecordingTransactionRunner` counts the transactions opened and records each commit.
- Room can resume a write that committed with a cancellation or an exception, which is how the
  Android tests cut an attempt short right after its claim (`RecipientRowStubs`). A GRDB write
  throws or commits, so the failure lands on the next step after the claim: the first pack
  cancels its task and throws `CancellationError`, or a trigger fails the first recipient row's
  move to `SENT` (`MessageRepositoryImplRecipientDeliveryTests`, `MessageRepositoryImplOutboxTests`).
- `MessageRepositoryImplSendOrderTest` starts its sends on the test scheduler and lets them queue
  in launch order. Here each send's task starts once the one before it waits (on the socket, or
  in its conversation's queue, `KeyedSerialExecutor.waiterCount(for:)`), and a slow pack is held
  on a gate; the bounded socket wait runs on a `TestClock` (`FakeWebSocketRepository`'s
  `awaitConnected` stub).
- `MessageRepositoryImplHintTest`, `a group chunk the socket takes in part counts the copies that
  went`: the second half sends a second message, since the first one's recipient rows stay in
  the database, where Android's mocked DAO forgets them.
- `MessageRepositoryImplReceiptRaceTest`: Android's fake DAO applies the receipt inside the send;
  here the faked socket write applies it through the repository, on the real SQL, at the same
  point. The sweep that lands as a resend's row enters `SENDING` runs from the attachment check
  right after the claim, the first step after that write.
- `MessageRepositoryImplAttachmentTest` hands the real `RoomOutgoingAttachments` a mocked
  `TransferManager`. `TransferManager` is a final class here, so the test's `StubbedTransfers`
  wraps the real `RoomOutgoingAttachments` and answers the five calls it forwards to the transfer
  layer itself, with Android's stubs: `replayOf` sends, `resumeClaimed` (Android's
  `transfers.resend`) answers the step the case sets, `resendAsNew` answers nil, `cancel` answers
  false unless the case sets true, and `failForLostSource` fails the message through the real
  `TransferStore`. Each of those calls is recorded, for Android's `verify` and `never()`. The cases
  past the replay window run the real `TransferManager` over the test tables, as Android's
  `realTransfers` does, with a real `TransferRunner` that runs no pass (Android's mocked runner),
  `FakeTransferScheduler` for `CountingScheduler`, and `FakeExportDirectory`; the parts the cases
  never reach throw. The pack the resend is held in is held by a pair of `TestGate`s in the fake
  Navia's answer, where Android uses two `CompletableDeferred`s.

Attachment repositories: every case of `OutgoingAttachmentRepositoryImplTest`,
`IncomingAttachmentRepositoryImplTest` and `WhistleAttachmentsRepositoryImplTest` is ported under its name, over the real stores on a
SQLCipher database of its own (`TestDatabase`), where Android runs Room in memory or mocks the
DAOs. The transfer fakes these tests share with NyxAttachmentsTests (the picked sources, the
session check, the scheduler, the export directory, and the conversation, message and item rows)
moved into NyxTestSupport (`AttachmentTransferFakes.swift`). Cases ported another way:

- `OutgoingAttachmentRepositoryImplTest` mocks the three DAOs and records each call, and the
  transaction's begin and commit, in one list. Here the rows land in the tables, the SQL write
  log (`TestDatabase.logWrites()`, and triggers of the test for the item and preview inserts)
  records each write, and the transaction runner writes its begin and its commit into the same
  log from inside the transaction, so a transaction that rolls back leaves no line. The full disk
  is a trigger that fails the item insert, with GRDB's `DatabaseError` for Android's
  `IOException`. The second write of the names case goes under a second message id, as a real
  table keeps the first. `should leave the file to the row and no key in the draft once stored`
  checks that the copy of the key taken from the draft for the row (`VoiceDraft.Taken.key`) is
  zeroed, where Android checks the row's array: the `Data` the row carried is wiped with the
  limits of `Data.wipe()`, which a test cannot see.
- `IncomingAttachmentRepositoryImplTest`, `should write the message, the items and the previews in
  one transaction`: the runner throws inside the GRDB transaction once the block has returned, as
  Android's throws inside `withTransaction`.
- `WhistleAttachmentsRepositoryImplTest`, `should return a body that came from the thread DID while
  the older value was carried over`: the racing runner stores the narrower body through the
  repository before it opens the carry-over's transaction, as Android's does.

iOS adds `OutgoingAttachmentRepositoryImplTests`' `should wipe the key taken for the row when the
rows are not stored` and `should drop a type's parameters at the first semicolon, by code point`,
`IncomingAttachmentRepositoryImplTests`' `should build the deletes on the first item fetched only,
and wake them on each one` and `should build the deletes again on the next item fetched after a
build that threw`.

Every Android case of the group repository's fourteen test classes is ported under its name.
Cases ported another way:

- `GroupRepositoryImpl*Test`: the repository runs over a real SQLCipher database in every
  class (`GroupHarness`, `Tests/NyxDataTests/Support/GroupTestSupport.swift`), where
  `GroupRepositoryImplMembersTest` mocks the DAOs, `GroupRepositoryImplRosterOutboxTest` fakes
  two of them and mocks the rest, and `GroupRepositoryImplTwoGroupsTest` mocks the invite DAO. A DAO
  call a mock verifies or captures is read back from its table, and a mock's answer is a row the
  test writes: the accept cases of `GroupRepositoryImplMembersTest` run with our own row and the
  group's conversation in place, where the mocks answer null for both. Navia, the socket, the
  profile and the advertiser are fakes that record their calls (`GroupFakeNavia`,
  `FakeNaviaRepository`, `FakeWebSocketRepository`, `FakeUserRepository`,
  `FakeMediatorAdvertising`), and those records stand in for `verify`, `never()`, `inOrder` and
  `clearInvocations`. The numbered transaction runner and its `beforeNextTransaction` hook
  are `GroupTestTransactions`: a write that has to share a transaction with another is shown by
  failing that transaction as its block returns (`failNextAtEnd()`), after which neither is there,
  and a check that has to run inside it by a write committed right before it opens (`beforeNext`),
  as `should read our membership and the inviter's in the transaction that stores the invite`
  adds the inviter's row and then deletes ours. Mockito's suspending answers wait at `TestGate`s;
  where `should not lose a newer roster when an accept lands during a replay` runs the scheduler
  while the accept waits on the roster lock, the port yields a hundred times before it opens the
  gate. `should report a failure when the roster queue cannot be read` closes the database, where
  the fake DAO throws; `GroupRepositoryImplOwnLeaveTest`'s chat handler is the domain's
  `IncomingChatMessageHandler` over `FakeMessageRepository`; `BuildConfig.FIXED_MEDIATOR_DID` is
  the mediator DID the harness builds the repository with; Robolectric's `ShadowLog` is the
  `RecordingLogSink` the repository's log writes to, and `BuildConfig.DEBUG` is `#if DEBUG`.
- A store is a concrete type, so the reads Android counts on a wrapped or mocked DAO are counted on
  the test database: `TestDatabase` traces every statement its connections run
  (`NyxDatabase.open(passphraseProvider:directory:applySchema:statementObserver:)`, GRDB's
  `Database.trace`) and counts it by the store's SQL (`StatementLog`, the stores' `…SQL`
  constants). `GroupRepositoryImplTwoGroupsTest`'s `should clear roster DIDs holding LIKE
  wildcards against the stored rows, with no lookup per entry` and `GroupRepositoryImplMembersTest`'s
  `should check a roster's entries against one read of what is spoken for, not one query per
  entry` and `should read nothing about other groups or conversations for a roster of members we
  already know` keep Android's counts that way. `should read the invite and check the accepter's
  DID in the transaction that adds the member` checks that the accept opens one transaction and
  that failing it leaves neither the member nor the roster row; the checks that share it are the
  `beforeNext` cases beside it.

Invite repository: `InviteRepositoryImpl` is ported member by member. The pending-connection
records and their index live in Navia's store under `pending_connections`, in the JSON Android
writes, so a record reads the same on either platform; the index's timestamps are read with
NyxProtocol's `JSONObject.optLong`, which reads a number or a numeric text as org.json does.
Where it differs:

- Logs name a failure by its kind or type, with no emoji and no redacted DID or nonce prefix,
  where Android logs `LogRedaction` prefixes and emoji in its flow lines. The two lines Android's
  tests read keep Android's text: `INVITE-ACCEPT not confirmed by the mediator (<reason>) - kept
  for a retry` and `Resumed X of Y unconfirmed invite accept(s)`. The flow lines go to a `NyxLog`
  of their own in the contacts category, Android's `INVITE_FLOW_SENDER` tag.
- A cancelled caller: `generateInviteLink` answers an error whose cause is the
  `CancellationError`, and `sendAuthMessage`, `sendInviteMessage` and
  `deletePendingConnection` answer it as their failure, where Android throws
  `CancellationException` out of each; the domain's use cases throw it on
  (`GenerateInviteQrCodeWithRetryUseCase` with no failure recorded and no retry), through
  NyxFoundation's `AppResult.rethrowingCancellation()`, the helper the repository uses on every
  `NaviaRepository` answer. `acceptInvitation`,
  `resumeUnconfirmedAccepts`, `findPendingConnection`, `pendingInviteDids` and
  `sweepExpiredInvites` throw it, as Android does. `NaviaRepositoryImpl` answers a cancelled call
  as an error caused by the cancellation; the repository throws it on from there.
- An invite whose caller is cancelled during the store of its pending connection or the index
  write after it (a throw past the store) removes the record and any index entry it got, in a
  task of its own the cancellation does not reach, and closes the pairwise DID's advertise as a
  deleted invite does (`advertiseLater`): a record left unindexed would never be swept, for a QR
  code never handed out. Android leaves that record behind; the normal path keeps Android's
  order, store then index.
- The `IfOpen` path reads Navia's `not found`, in any case, as a missing record
  (`NaviaManager.isMissingEntry(_:)`), and any other failure as `"<operation>: <message>"`
  (`NaviaManager.failureMessage(of:)`, internal to NyxNavia, since Navia's message quotes DIDs and
  keys: NyxBackup reads a missing entry through `isMissingEntry(_:)`), as Android reads
  `DidCommException.message`.
- An INVITE the socket refuses for its state (`WebSocketSendError`, or a hinted batch it does not
  take whole) reads as `Connection lost. Please try again.`, Android's `IllegalStateException`; a
  frame refused for its size (`FrameTooLargeError`) is the failure itself, as on Android.
- `unconfirmedAccepts` is hot with no replay: each access registers a stream that keeps the
  newest cue it has not taken, Android's `MutableSharedFlow(extraBufferCapacity = 1,
  onBufferOverflow = DROP_OLDEST)`.
- A Keychain read of the server DID that fails ends the invite with `Failed to get server DID`
  rather than minting a second server DID (see Platform differences, Keychain failures); a save
  that fails is logged and the DID is still used, as Android's `apply()` cannot fail.
- Known gap, as on Android: `generateInviteLink` advertises the new pairwise DID as class
  `connection` before it stores the pending connection. When the store write fails, the invite
  fails and the DID stays advertised with nothing receiving on it; nothing undoes the advertise
  on either platform.

Every case of `InviteRepositoryImplTest` and `InviteAcceptMessageOrderingTest` is ported under its
name. Cases ported another way:

- Android mocks the message and contact repositories, `NaviaRepository` and `NaviaManager`. Here
  `InviteHarness` records the message and contact calls and passes them on to the real
  repositories over a SQLCipher database (`MessageHarness`), so `AcceptWorld`'s
  conversation table is a real one, and a test that fails a call stubs it. The pending-connection
  records sit in one in-memory store (`PendingStore`) behind both NyxTestSupport's
  `FakeNaviaRepository` and `FakeInviteNavia`, which throws Navia's own error for a key it does
  not hold. Android's `stubAcceptable`, whose stubs answer the record for every key, is the record
  under its nonce; the index then reads as empty, as the record read as an index does.
- `should accept a nonce once when two accepts of it run side by side`: the first accept's
  confirmation holds until the second waits for the accept lock (`acceptLockWaiterCount`), where
  Android yields on the test scheduler; the lookup of a committed accept answers none, as
  Android's mock does, since the real table would find the first accept's conversation.
- `should keep a new offer in the index when a nonce is burned at the same time`: the held index
  write waits until the other index change waits for the index lock (`indexLockWaiterCount`) or
  has finished, where Android waits up to a second of virtual time.
- The three `... while the socket stays connected` cases run the resume's retry delay on
  `VirtualTime` through the use case's sleep seam, Android's `advanceTimeBy`; `runCurrent()` and
  the `backgroundScope` collectors are waits on the socket's calls and the cue readers, and a cue
  read that ends at once when none is buffered (`holdsCue`).
- `should commit nothing and keep the nonce when the mediator does not confirm the INVITE-ACCEPT`
  runs once per outcome on a harness of its own, where Android loops with `clearInvocations`.
- `verify(naviaManager, never()).packMessage`, a hint packed on a Navia it would open, is no
  control frame packed with `openNavia`. The `never()` checks of `get`, `insert`, `update` and
  `remove` hold by construction: `InviteNavia` has only the `IfOpen` operations.
- `ShadowLog.getLogsForTag("INVITE_FLOW_SENDER")` reads the flow log's own sink. Swift's
  `CancellationError` has no message, so the cancellation cases check its type only.
- iOS adds the cancellations above: a `NaviaRepository` call that answers as cancelled at each
  step of an accept and of an invite (no record left stored), a caller cancelled during the
  index write (`should leave no pending connection behind when the caller is cancelled mid index
  write`), and a
  cancelled `sendAuthMessage`, `sendInviteMessage` and `deletePendingConnection`. It also adds the server DID's Keychain cases: a read that fails, a DID
  already stored and a save that fails, where Android's tests leave `getString` unstubbed.
- `InviteAcceptMessageOrderingTest` runs the real `WebSocketManager` (fed frames directly),
  `WebSocketRepositoryImpl`, `IncomingInvitationHandler` with the real
  `ProcessInviteAcceptUseCase`, and `IncomingChatMessageHandler`, over the real message and
  contact repositories. Android registers the handlers through `WebSocketInitializer`, which is
  not ported yet (S2.6), so the test registers the two it needs on the repository under the
  initializer's ids and in its order, rather than through S2.6's pipeline support. The slow
  accept holds its compare-and-set on a gate until the message behind it is decoded, where
  Android delays it 5 s of virtual time; `advanceUntilIdle()` is a wait until the pipeline holds
  no frame (`WebSocketManager.inboundBacklog`).

QR codes: `QrScanRepositoryImpl` validates a scanned code as Android does, field by field and in
UTF-16 code units, reading the first JSON object of the text as org.json does. Its camera half
follows Android's: `getCameraPermissionState()` answers `granted` once the camera is authorized
and `denied` in every other state, `notDetermined` included, as `checkSelfPermission` answers
`PERMISSION_DENIED` before the user was asked (see Platform differences, Camera permission);
`requestCameraPermission()` reads the state the scanning screen's request left;
`startScanning()` yields `.loading` and stays open; `stopScanning()` releases nothing, the screen
does; `hasCameraHardware()` asks for a default video device, Android's three camera features.
`QrScanRepositoryImplTests` adds the UTF-16 count of the name, the permission mapping, the
hardware read, the start of a scan, and the shipping initializer on the simulator.

`QrCodeGenerator` renders with Core Image (see Platform differences, QR rendering). Not ported:
`generateQrCodeForDarkTheme`, which nothing calls, and the foreground and background colour
parameters, which ZXing's `BarcodeEncoder.createBitmap` ignores: the code is black on white on
both platforms. `QrCodeGeneratorTests` reads each code back
with `CIDetector` and checks the size, the layout, the level and quiet zone, the colours, the
failures, ZXing's capacity at each boundary, the missing ECI designator and the reading of ZXing's
own code; `QrScanDegradedDecodeTests` reads a contact code back with Vision at two or three pixels a
module, blurred and at low contrast. Android's `QrCodeGeneratorTest` pins the same level and quiet
zone, and its `QrDecodeDegradedTest` the same degraded reads with zxing-cpp.

Not ported here: the Hilt bindings, which the composition root makes; `NyxChat.initializeLocale`,
the language set again from the saved code at app start, which the composition root ports (see
Platform differences, App language); `LocaleManager.updateLegacyLocale`, private and called by
nothing. The other Android tests that build these classes are ported with what they test:
`AutoDownloadPolicyTest` and `TransferFakes` with the attachment transfers,
`InviteAcceptMessageOrderingTest` is ported with the invite repository (see Invite repository
above), `IsolatedProcessStartTest` and
`KeyFreeEntryPointsImportsTest` (which name `LocaleManager` among the classes a key-free start may
build) with the app's start (see Composition root), and `SettingsViewModelTest` with the settings screen.

## Composition root

NyxAppCore is the composition root: nyx-android's `NyxChat`, the Hilt modules of `di/`,
`MainActivity`, `AppContent`, `MainNavigation` and `MainScreen`. `App/` holds the entry point
(`NyxApp`, which adapts `NyxAppDelegate` and shows `AppRootView`), `Info.plist` and the
entitlements. nyx-android paths are under `app/src/main/java/com/nyx/nyxchat`.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| App graph | Hilt's `SingletonComponent` (`di/*.kt`), its database-backed members behind `dagger.Lazy` | `AppContainer`, key-free, one instance of each member built the first time it is asked for (`Singles`, a lock for each member's build, as `DoubleCheck` has one for each binding), over `AppPlatform` (the build's settings, the app's directories and Keychain groups, the notification center, the process lifecycle and the liveness monitor's view of it, the remote notification registration); `SessionContainer`, the database-backed members, built at the first `AppContainer.session()` over a database handle that is closed until the PIN's session start opens it (`SessionDatabaseLock`, a `DatabaseLock` whose open and close run away from the caller's actor, and whose close does nothing while the graph was never built); the adapters between them (`Container/Adapters.swift`) | Done | KeyFreeProcessStartTest | KeyFreeProcessStartTests, SinglesTests, SessionOpenTests |
| Link previews | `di/` (Hilt's bindings for `LinkPreviewSettingRepository`, `LinkPreviewSource`, the thumb fetcher) | `AppContainer.linkPreviewSettingRepository` (over `autoDownloadPreferences`), `linkPreviewSource` (`LinkPreviewFetcher.production(thumbnailer:)`), `attachmentViewStore`'s `messageStore`, and `AppShell`'s `BuildLinkPreviewUseCase`, `GetLinkPreviewEnabledUseCase` and `SetLinkPreviewEnabledUseCase`; no composition-root dependency has a default argument | Done | | LinkPreviewWiringTests |
| Process start | `NyxChat.onCreate`, `MainActivity.onCreate` and `onStart` | `NyxAppDelegate`: `InstallReset` (with no container, no shell and `AppStartFailedView` when it keeps throwing), the container, the background tasks' registration, the notification centre's delegate, then `AppContainer.startProcess()` | Done | KeyFreeProcessStartTest, KeyGateUseTest (but its NyxNavia part, see Navia), KeyFreeEntryPointsImportsTest, ApplicationInjectionTest (one case), IsolatedProcessStartTest (one case) | KeyFreeProcessStartTests, KeyGateUseTests, KeyFreeEntryPointsImportsTests, ApplicationInjectionTests, AppBundleTests, AppDelegateStartTests |
| Navigation | `ui/navigation` (`Destinations`, `NavigationHandler`, `NavigationEvent`, `ObserveNavigationEvents`), `NavigationViewModel`, `MainNavigation` | `Destinations`, `AppDestination`, `BackStack`, `ScreenNavigation`, `NavigationHandlerImpl`, `NavigationViewModel`, `AppRouter` (`ScreenStore`, each entry's view models, `hiltViewModel()`'s store), `AppShell+Screens.swift`, `DestinationView`, `MainNavigationView` | Done | NavigationTest (androidTest), NavigationViewModelTest, NavigationEventTest | NavigationTests, NavigationViewModelTests, NavigationEventTests |
| Main screen | `ui/main/MainScreen.kt`, `MainViewModel`, `components/BottomNavigation.kt`, `ui/calls/CallsScreen.kt`, `CallsViewModel` | `MainTabView`, `MainViewModel`, `BottomNavigation`, `CallsScreen` ("coming soon", as Android's), `CallsViewModel` | Done | MainViewModelTest | MainViewModelTests, MainScreensTests |
| App-wide modals | `ui/modal/GlobalModalManager.kt`, the modal host of `Navigation.kt`, `InviteConnectionModal` | `GlobalModalManager` (`GlobalModalUseCases`, its modal states), `GlobalModalsView`, `InviteConnectionModal`, `InvitationPrompterRelay` (the incoming invitation handler's prompter, connected to the manager once the shell is made) | Done | GlobalModalManagerTest | GlobalModalManagerTests, MainScreensTests |
| Banners | `AppViewModel`'s network status and version update, `AppContent`'s banners, `error/ErrorMessageConverter.kt` (`toBannerMessage`) | `AppBannerViewModel` (`AppBanner`; it shows the app's errors as notices of `InAppNotifier`), `BannerMessage` (NyxDomain, resource only: Android's `Text` case went with `20a8474`), `AppBannerView` | Done | ErrorMessageConverterTest (all but its three `toAppError` tests, see Screens) | ErrorMessageConverterTests, AppBannerTests |
| Security warning | `AppViewModel`'s integrity half, `AppContent`'s dialog | FeatureLock's `SecurityWarningViewModel` (Screens, Security warning), which `AppShell` holds and `AppRootView` draws over the app | Done | AppViewModelTest | SecurityWarningViewModelTests, in FeatureLockTests (Screens) |
| Notification taps | `ui/notification/NotificationIntents.kt`, `NotificationRouteHandler.kt`, `MainActivity.onNewIntent` and its starting intent | `NotificationRoute`, `NotificationRouteHandler`, `NyxAppDelegate` as `UNUserNotificationCenterDelegate`, `AppShell.handleNotificationTap(_:)` and `handleNotificationTap(categoryIdentifier:userInfo:)` (the backup reminder's category), `MainTabView` taking the tab and the backup request | Done but the cases in Push | NotificationIntentsTest, NotificationRouteHandlerTest, NotificationTapNavigationTest | NotificationIntentsTests, NotificationRouteHandlerTests, NotificationTapNavigationTests |
| APNs | `NyxMessagingService.onNewToken`, `FirebasePushTokenClient` | `NyxAppDelegate`'s token callbacks into `APNsTokenClient`, whose token nobody waits for goes to `PushWakeHandler.onNewToken` | Done | NoFirebaseBeforePinTest, WakeNotifierCallersTest, IncomingNotifierCallersTest | NoFirebaseBeforePinTests, WakeNotifierCallersTests, IncomingNotifierCallersTests |
| App lock lifecycle | `ProcessLifecycleOwner` into `AppLockObserver`, the lock's navigation to the login screen | `ProcessAppLockLifecycle` over `ApplicationProcessLifecycle`, `FileAppLockBackgroundStore`, the lock's `navigateAndClearStack(Destinations.login)` | Done | | FileAppLockBackgroundStoreTests, ProcessAppLockLifecycleTests |
| Backup and transfer | `di/BackupModule.kt`, `TransferModule.kt`, `AppContent`'s `SupersededScreen`, `MainNavigation`'s four backup routes | `AppContainer+Backup` (`backupWorkHold`, `restoreFlowStore`, `erasedNoticeStore`, `backupArchive`, `recoverInterruptedRestore`, `transferForeground`, `transferSessions`, `socketHold`, `deviceWipe`, `retireDevice()`), `DestinationView`'s four screens, `AppRootView`'s superseded screen, the `workHold` of `AppLockObserver` (see Backup, Screens and wiring) | Done | | BackupWiringTests, NavigationTests, KeyFreeProcessStartTests |
| Process death | `ui/security/LaunchIntents.kt`, `ProcessInstanceState.kt`, `MainActivity`'s restore | Nothing to restore: the router lives in the process, and the app opts into no restoration and takes no URL | Done | ProcessDeathRestoreTest, MainActivityRestoreWiringTest, LaunchIntentsTest, ProcessInstanceStateTest | ProcessDeathRestoreTests, MainActivityRestoreWiringTests |
| Background tasks | WorkManager and JobScheduler, declared in the manifest | `BGTaskSchedulerPermittedIdentifiers` and `UIBackgroundModes` in `Info.plist`, each identifier registered by `NyxAppDelegate` before the launch ends (Transfer scheduling above), with a launch handler isolated to no actor (`launchHandler(_:otherwise:)`), since the system calls it on a queue of its own | Done | | AppBundleTests, BackgroundTaskLaunchTests |
| Attachment wiring | `di/AttachmentExportModule.kt` and `di/TransferModule.kt`, `ChatScreen`'s pickers, `RECORD_AUDIO` request and export contracts, the picked items' `content://` URIs | `PickedFiles` (the attach sheet's picks, kept as copies, the provider of `CapturedFrameSources`, an app lock cleanup), `SystemPickStaging` (`AttachmentPickStaging`), `SystemAttachmentPicking` for each chat entry, `SystemMicrophonePermission`, `ExportLauncher` (`AttachmentExportLauncher` over `ShareSheetExport` and `DocumentPickerExport`, presenting once nothing over the app is coming or going, `PresentationSettle`), `TranscoderVideoLength`, `LogoutEmptyingTransfers`, the environment's `attachmentImageLoader` and `attachmentExportLauncher` set by `AppRootView` | Done | | PickStagingTests, AttachmentWiringTests, AttachmentExportLauncherTests |
| Camera and viewer | `ChatScreen`'s `PhotoCaptureScreen` over the chat while `uiState.showCamera`, with the view model's camera members; its `ChatStatusBanner` (`WhistleBanner`) and its `CloseWhistleConfirmationModal` while `uiState.showCloseWhistleConfirmation`, with `viewModel::onCloseWhistleConfirmed` and `viewModel::onCloseWhistleDismissed`; `MainNavigation`'s `ATTACHMENT_VIEWER_ROUTE` composable and `AttachmentViewerScreen`'s `hiltViewModel()`; the lock's `navigateAndClearStack(LOGIN)`, which takes both down | `ChatCamera` (`ChatCameraHandling`, which `ChatViewModel` conforms to), `ChatWhistleSlots` (`ChatCloseWhistleHandling`, which `ChatViewModel` conforms to), `AppShell.chatCamera`, `chatScreenSlots(_:)`, `chatCameraInputs(_:)` and `chatCloseWhistleConfirmation(_:)`, the chat's slots in `DestinationView`; `AppShell.attachmentViewerViewModel(_:conversationId:attachmentId:)`, `DestinationView`'s viewer, `ScreenNavigation.attachmentViewer(_:)`; `AppShell.isAppLocked`, which the camera, the viewer and the QR scanner read | Done | | ChatCameraTests, ChatScreenSlotsTests, ScreenLockTests, AttachmentViewerWiringTests, NavigationTests |
| Root view | `AppContent`, `MainActivity`'s `FLAG_SECURE` | `AppRootView`: the banner over the navigation, the security warning over both, the privacy cover while the "Screen security" switch is on, the theme | Done | | |

What the process start runs, in order (`AppContainer.startProcess()`): the saved language; the app
lock, then the socket's liveness monitor, on the one process lifecycle, so the lock decides first
on a return to the foreground; `forgetAlerts()` on each return to the foreground (`MainActivity`'s
`onStart`); the empties of what an earlier process left (`ExportDirectory.emptyAtStart(_:)`,
`AttachmentFileStore.emptyTmpAtStart()`, `PickedFiles.empty()`); the device's integrity check, and the certificate pins'
check in debug builds; and `WebSocketInitializer.start()`. Before it, the app delegate resets what an earlier install left
(`InstallReset`: the Keychain, the stores in the container and the vault), so no store of a key
reads it, and registers the background tasks. None of it derives a key, opens Navia or opens the database.
When the reset still throws after three tries, the delegate makes no container and no shell for
the process, so no store of a key reads what the earlier install left and nothing set up then is
lost to the reset the next launch runs again: `NyxApp` shows `AppStartFailedView`, and each
background task the system launches ends at once, failed.

The session's database opens away from the main actor, in the PIN's own step: `AuthenticationStateManager`
runs the unlock and the session's start as one (`unlockAndStartSession(unlock:opened:)`, under the
session lock, so a lock's close finishes before an unlock begins), and the start opens the key
gate, then the database (`DatabaseLock.openForSession()`), then turns `isAuthenticated` true. A
start that throws closes the gate again and starts nothing. The shell's `isSessionOpen` is
`isAuthenticated`, so the screens past the PIN are built once the database is open, drawing the
background until then, and are gone with the lock; the modal host's use cases take the session the
same way. The open derives the key of each of the database's connections and brings the file to
its schema, so no view's body waits for it, and no request for another member waits for it
either, since each member's build has a lock of its own. The lock closes the database after the
inbound handlers have finished and before Navia (`SessionOpenTests`).

The container holds one instance of each shared object: one `ChatTurns`, which the whistle
transfers and the blob deletes take their turns in; one `WhistleBlobDeletes`, which
`TransferManager` and `IncomingAttachmentRepositoryImpl` both take; one `AttachmentPlayers`,
`AttachmentMemoryCache` and `ExportDirectory`, which the player factory, the image loader and the
exporter use and `TransferLockCleanup` empties at the lock; and `TransferManager` over that
`ExportDirectory`. The session's repositories, `MessageRepositoryImpl` and `GroupRepositoryImpl`
among them, are built over the database the session opened.

The chat's attachments are wired over those single objects. Its view model plays voice notes
through `OpenAttachmentPlayerUseCase` and `CloseAttachmentPlayerUseCase` over the one
`AttachmentPlaybackRepositoryImpl` (the player factory over the one `AttachmentPlayers`), exports
through `ExportAttachmentUseCase` over the one `AttachmentExportRepositoryImpl`, and hands back
the picks it no longer holds to the one `SystemPickStaging`. `AppRootView` puts the one
`AttachmentImageLoader` (over the one `AttachmentMemoryCache`) and the one `ExportLauncher` in
the environment of every screen; the chat screen takes a `SystemAttachmentPicking` of its own
entry, which keeps each picker's delegate until it reports, and the one
`SystemMicrophonePermission`. The attach sheet's picks are copies (`PickedFiles`,
`Application Support/picks/`, excluded from backups, `completeUntilFirstUserAuthentication`), the
provider of `CapturedFrameSources`: the preparer's `releaseGrant` deletes a sent pick's copy once
its item is encrypted, and the app lock (an `AppLockCleanup`), every start and a logout
(`LogoutEmptyingTransfers`, after `TransferManager.stopAtLogout()`) empty them all. The
transcoder reads a picked video from its copy (`AVFoundationVideoTranscoder(resolvePick:)`), and
the attach sheet refuses one over 15 minutes by the transcoder's probe (`TranscoderVideoLength`).
The Settings tab's saved state is the HOME entry's (`screen(entry)`), so clearing the stack to
the login at a lock or a logout drops a rename draft with it, as Android's `SavedStateHandle`.

The mediator is the build's: `NyxMediatorWebSocketURL` and `NyxMediatorDID` in `Info.plist`, which
the build fills in from `BASE_URL_WEBSOCKET` and `FIXED_MEDIATOR_DID`, as Android's `BuildConfig`
fields. Both come from `Config/Mediator.xcconfig`, which is not committed, as Android's `.env`
is not, and which `Config/Base.xcconfig`, the project's base configuration, includes; a build
without it has no mediator, builds the socket over `UnconfiguredMediatorConnecting`, which fails each dial
without reaching the network, and the directory has no origin.

`WebSocketInitializer`'s handler and use case closures throw (`@Sendable () throws -> X`), so a
handler resolved outside a session gets the session's graph over a closed database, and its first
query fails with `NyxDatabaseError.closed`, an error of the handler like any other.

Cases ported another way, or not ported:

- `KeyFreeProcessStartTest`: the start is `startProcess()` itself, after the members the
  background tasks' registration builds, the socket's liveness monitor following the harness's
  lifecycle (`AppPlatform.livenessLifecycle`) in place of `UIApplication`'s, which a package test
  does not have; `WebSocketLivenessMonitorTests` runs the monitor over fakes. Android's network
  callbacks are the monitor's. The construction count of `DidComInterface` has no counterpart:
  Navia is constructed only by an open, which the gate counts. The push-started process is the
  extension's on iOS (`NSEKeyFreeTests`); the app's part, a token and the notifier, is `a token
  and the notifier derive no key, open no Navia and build no database`.
- `ProcessDeathRestoreTest`: a process is what `SimulatedProcess` holds, the router, its store and
  the route handler, and a recreation in the process draws the same router again, as a scene does.
  `should open on the PIN and load no conversation when the starting intent deep links to a
  conversation` is `should open on the PIN and load no conversation when a notification tap starts
  the process`, the one way a launch names a screen; `should follow the deep link past the PIN when
  the starting intent is not cleaned` has no counterpart, since there is no URL to follow.
- `MainActivityRestoreWiringTest`: its ratchet reads `MainActivity`'s calls; iOS's reads the app's
  sources, `Info.plist` and the entitlements for any restoration or URL, with cases of its own
  (`should report a scene's saved state`, `should report a URL handled by a view`, `should report a
  continued user activity`, `should report a URL type, an activity type and associated domains`)
  beside `should report nothing for an activity wired as the probe is` and `should not count the
  calls written in comments`.
- `LaunchIntentsTest` and `ProcessInstanceStateTest`: no intents and no saved instance state.
- `ApplicationInjectionTest`: `the app lock starts before the liveness monitor` is ported; its
  other cases pin Hilt's field injection, SQLCipher's library load and WorkManager's
  configuration, none of which iOS has (SQLCipher links at build time).
- `IsolatedProcessStartTest`: iOS has no isolated decoder process and no Media3. `in the app's
  own process onCreate empties what a crash left in tmp, reading no row` is the process start's
  `emptyTmpAtStart()`, which `KeyFreeProcessStartTests` runs with no session opened and
  `AttachmentFileStoreTests` pins.
- `KeyFreeEntryPointsImportsTest`: the key-free entry points are the extension and NyxPushCore,
  whose package dependencies leave out the database, Navia and the keys; the scan pins the names
  too. Its decoder root has no counterpart.
- `MergedManifestTest`: Firebase, backup rules, the isolated decoder, Android's services and
  providers and WorkManager's start-up have no counterpart; the background tasks and their mode
  are `AppBundleTests`, the entitlements `EntitlementsTests`.
- `UiLayerImportsTest`, `DomainLayerImportsTest` and `DataLayerImportsTest` scan the layers'
  imports; on iOS each layer is a package target whose dependencies keep it from the others, and
  NyxAppCore alone sees every module.
- `AppViewModelTest`: its ten cases are the security warning's, ported as
  `SecurityWarningViewModelTests` with the view model in FeatureLock; the banner half has no
  Android test, and `AppBannerTests` pins it.

### Camera and viewer

The in-app camera is the chat's, as on Android, where `ChatScreen` draws `PhotoCaptureScreen` over
the chat while `uiState.showCamera`: it has no destination of its own, and the chat stays on top
of the stack while it is up. `DestinationView` hands the chat `AppShell.chatScreenSlots(_:)`,
whose camera slot is FeatureCamera's `PhotoCaptureScreen` (`ChatCamera`):

- an `AVCaptureCamera` of its own for each opening, as Android's `CameraContent` remembers its
  CameraX use cases while it is composed; making one sets nothing up, and the screen keeps the
  first it is given;
- the app's one microphone grant, the chat mic's `SystemMicrophonePermission`, through which
  "Allow camera" opens Nyx's page in Settings;
- the conversation's `offersVideo` as the camera's `videoEnabled`, and `AppShell.isAppLocked`,
  each read as the chat draws the camera (`AppShell.chatCameraInputs(_:)`);
- the chat coming back from a screen pushed over it with the camera up (a joined group's chat,
  pushed from the invite sheet) binds the camera again: the screen let it go as the chat
  disappeared, and appears again with a fresh model, as Android composes `PhotoCaptureScreen`
  afresh when the chat comes back;
- what the camera hands back goes to the chat's view model, each to the member Android's
  `ChatScreen` hands it to (`ChatCameraHandling`): `onPhotoCaptured`, `onCameraClosed`,
  `newCameraVideo`, `onCameraVideoRecorded` and `onCameraVideoDiscarded`, whose use cases keep the
  frames and the recordings in the app's one `CapturedFrames` and `CameraVideos`, which the app
  lock empties (`appLockCleanups`).

The chat's other two slots are NyxDesignSystem's whistle components (`ChatWhistleSlots`), drawn
as Android's `ChatScreen` draws them, the same for every chat:

- the status banner under the header is `WhistleBanner`, as `ChatStatusBanner.kt` draws it: the
  message FeatureChat picks (`ChatStatusBannerContent`), in the error tone for a closed whistle, a
  group we left and one whose creator removed us, in the neutral tone for a pending whistle, with
  no action; an active one-to-one chat, group or whistle shows none;
- the close confirmation is `CloseWhistleConfirmationModal`, drawn while
  `showCloseWhistleConfirmation`, which only a live whistle's "Close whistle" sets
  (`canCloseWhistle`): its Close goes to the view model's `onCloseWhistleConfirmed()` and its
  Cancel, a tap on the scrim and VoiceOver's escape to `onCloseWhistleDismissed()`
  (`ChatCloseWhistleHandling`, `AppShell.chatCloseWhistleConfirmation(_:)`).

The attachment viewer is a destination (`attachment_viewer/{conversationId}/{attachmentId}`), which
the chat's tile tap pushes over the chat, single top (`ChatEvent.openAttachmentViewer`). Its view
model is its entry's (`AppShell.attachmentViewerViewModel(_:conversationId:attachmentId:)`), built
once the session is open, over the session's messages and the app's one transfer manager, export
repository and playback repository, the chat's own: its video plays through the one
`AttachmentPlayers`, which the lock's `TransferLockCleanup` releases. Its header's back is
`navigateUp()` (`ScreenNavigation.attachmentViewer(_:)`), and the image and the export launcher
come from the environment `AppRootView` sets. The entry's view model is cleared when the entry
leaves the stack, by the back, by the navigation stack popping it (`AppRouter.path`) or by the
lock's navigation to the login, which closes its player, as Android's `onCleared()` does when
the entry is popped.

The app lock clears the stack to the login, which takes the chat with its camera, and the viewer,
off it, as on Android. The screens the lock leaves mounted beneath the login while the stack
changes read `AppShell.isAppLocked` (not authenticated, `!isAuthenticated`): the camera stops,
discards a recording under way and closes (`PhotoCaptureModel.onAppLocked()`), and the viewer
shows no notice.

## UI tests

`NyxUITests` drives the app from outside with XCUITest. It stays in the repository, but no gate runs
it: the scheme `Nyx` skips it in its test action, no agent starts it, and `scripts/parity/audit.py`
does not read it, so none of its tests counts as the port of an Android class. Run it from Xcode
when a flow needs the whole app, and read a pass there as one more check, never as coverage the
gates hold. nyx-android has one instrumented UI test, `NavigationTest`; the other flows are tested
there through their view models, which iOS ports too (see Features). The tests find the screens by
the English texts a user reads (`UIText`) and by Android's test tags.

What the gates run in their place are the unit tests of the view models, the screen models, the
screens and the modules of NyxLogic (`scripts/test-host.sh` and `xcodebuild test`). The second table
below names, for each of the 31 UI cases, the unit tests that hold what it asserts, and what only a
full app run shows.

The screen tests read a screen's view tree with ViewInspector (vendored in
`Packages/Vendor/ViewInspector`, 0.10.5) and drive the screen through its real view model over the
fakes of `NyxTestSupport`: the texts shown, whether a button is enabled, the state after a tap, and
the navigation event or callback a tap sends. Only the NyxKit test targets that read a tree list
the library, and `ViewInspectorIsolationTests` (NyxAppCoreTests) fails when any other target, the
app or an extension lists or imports it. A test never boots the app and never waits on a clock:
the view models run on a `TestClock`. Three limits come with the method:

- A screen's own `@State` cannot be written from a tree that no window holds, so a test of a field
  that the screen owns (the PIN pad's digits, the paste field of the transfer screen) drives the
  view model, or the content view a binding is handed to, and says so in its comment.
- A modifier ViewInspector does not read is out of reach: a context menu, the Reply accessibility
  action of a row, and the drag's own touches (`SwipeToReplyDrag` holds the drag's rules touch by
  touch).
- What a window, a scene or another process supplies is not in the tree: the real hit test of a
  finger on a row or a link, the system's share sheet and the share extension, the scene's trip to
  the background, the relaunch, and the app turning Serbian as a whole.

| Area | Android | iOS | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| Launch hook | None: `createAndroidComposeRule<MainActivity>` starts the installed app as it is | `UITestLaunch` (`NyxAppCore/Container/UITestLaunch.swift`), which `NyxAppDelegate` asks before it builds anything and again before the process starts; a launch without its arguments asks nothing. A launch with any of them runs over the platform with no mediator, whatever the build names, and the UI tests pass `-NyxUITest` on every launch, a relaunch among them. `-NyxUITestFreshStart` empties the app's container, the app group's push state and the picked language, so `InstallReset` empties the Keychain and the stores as on a new install; `NYX_UITEST_DIRECTORY` seeds the signed directory into the cache, under a repository with no origin, verified with the fixture's key (`SignedDirectoryVerifier.fixture`), whatever the shipped trust anchors hold; `-NyxUITestPinFailures` raises the stored total of wrong PINs (see Platform differences, UI tests); `-NyxUITestSeedChat` stores a conversation with a message of the peer's (`UITestLaunch.seedPeerName`, `seedPeerMessage`) once the PIN has opened the session, and `-NyxUITestStagedShare` stages a share and stores the conversation it can go into the same way (`UITestLaunch.seedSession(in:)` waits once for both; the app shell seeds nothing). The hook is compiled into debug builds only, which the UI tests run: its file is one `#if DEBUG` block and the app delegate names it only inside `#if DEBUG`, so a release build has no hook and reads none of its arguments | Done | | UITestLaunchTests |
| Test tags | `ui/NyxTestTags.kt`, set with `Modifier.testTag` | `NyxTestTags` (NyxDesignSystem), the same values, set with `accessibilityIdentifier` on the PIN keypad's keys, the Chats and Whistles round buttons, the chat's send button, the directory's search field and list, the detail's start button and the start form's message field and send button. Home is the Chats round button's identifier, which only the Chats screen draws, never the "Chats" text the tab button shares | Done | | NyxTestTagsTests, PinKeyboardTests |
| UI test copies | None: the instrumented test imports the app's code | The UI tests cannot import the app's modules, so `NyxUITests/Support` keeps copies: `LaunchHook`, `TestTag` and `UIText`, and the UI test bundle carries a copy of the directory fixture as a resource (`NyxUITests/Fixtures/directory_fixture.json`, which `DirectoryFixture` reads from `Bundle(for:)`). `UITestCopiesTests` (NyxAppCoreTests) reads those files and holds each launch argument to `UITestLaunch`'s, each identifier to `NyxTestTags`' under the same name, each text to the catalog string its doc line names in English (whole, or the part the line names), or in Serbian, to `AppLanguage`'s name, to `LogInViewModel`'s wrong-PIN message or to the directory fixture, and the fixture copy to `Packages/NyxCore/Tests/Fixtures/directory_fixture.json` byte for byte; a copy with no source fails it | Done | | UITestCopiesTests |

| UI case | What it asserts | Held by | Not held by a unit test |
|---|---|---|---|
| `AppLockUITests.testBackgroundPastTheTimeoutLocksIntoLogin` | After the 30 seconds picked in Settings, the app in the background comes back on Login, and the PIN opens Home | `AppLockObserverTests` (`should lock the session and navigate to login when the timeout has elapsed`, `should hand the policy the timeout the user chose in Settings`), `AppLockDeadlineTests` (`should show the PIN screen when the app returns after the deadline`, `should lock at the deadline of the shortest timeout`), `SettingsViewModelTests` (`persistsLockTimeout`), `LoginScreenTests` (`asksForThePasscode`, `rightPinOpensHome`), `SettingsScreenTests` (`lockAfterShowsThePickedRung`: Lock after reads "30 seconds" once picked, and saves it) | The real trip to the background past the timeout: the scene and the clock of a running app |
| `AppLockUITests.testShortTripToTheBackgroundKeepsTheAppOpen` | A trip shorter than the default minute leaves the app open | `AppLockObserverTests` (`should not lock when the timeout has not elapsed`, `should fall back to the shipped default when the user has never chosen a timeout`), `AppLockDeadlineTests` (`should cancel the deadline when the app returns before it`) | The real trip to the background: the scene of a running app |
| `LinkUITests.testAnAddressInASentMessageIsATappableLink` | An address in a sent message is a link, and a message with none has no link | `LinkDetectorTests` (`a bare domain is a link opened over https`, `text with no links gives none`), `ChatLinksTests` (`a tap opens the link by its tag, and a long press has the link's address to copy`), `LinkScreenTests` (`onlyTheAddressIsTheLink`: the address alone is the underlined link run, `tapOpensTheAddress`, `noAddressNoLink`, `composerHoldsTheTypedText`) | Where the laid out text puts the link on the screen: a finger on the real list |
| `LinkUITests.testALongPressOnAMessageWithALinkOffersToCopyIt` | A long press offers "Copy link", and the copy puts text on the pasteboard | `ChatLinksTests` (`a row with exactly one link offers the copy action, a row with two does not`), `SensitivePasteboardTests` (`copiesLocalOnlyAndExpiring`: what the copy writes to the pasteboard) | The context menu item, which ViewInspector does not read, and that `ChatScreen` hands the address to the pasteboard (`copyLink` is private to the screen) |
| `LockoutLadderUITests.testFirstLockoutLastsAMinuteAndRunsOut` | The fourth wrong PIN warns, the fifth locks for a minute ("59 seconds"), the lockout outlives a relaunch and runs out | `LogInViewModelTests` (`should say how many attempts are left after a wrong PIN, and warn in the modal before the last`, `should show the lockout modal at once when the screen opens on a lockout`, `should count a lockout down once a second, then end it and clear the screen`), `PinAttemptManagerTests` (`fifthAttemptLocksOut`, `attemptInfoStream`), `LoginScreenTests` (`wrongPinMessage`, `lastAttemptWarning`: the warning is a modal, not an inline line, `lockoutReplacesThePad`, `lockoutButtonExits`, `lockoutRunsOut`: the pad comes back when the countdown ends) | That the lockout outlives a relaunch: the stored attempts of a running app |
| `LockoutLadderUITests.testSecondLockoutLastsFiveMinutes` | The second rung locks for 5 minutes and reads "4 minutes" | `PinAttemptManagerTests` (`lockoutLadder`, `durations`), `LogInViewModelTests` (`lockoutLadderReadings`), `LoginScreenTests` (`lockoutLadderReadsOnTheScreen`: the modal reads "4 minutes", "29 minutes", "59 minutes" and "23 hours") |  |
| `LockoutLadderUITests.testThirdLockoutLastsThirtyMinutes` | The third rung locks for 30 minutes and reads "29 minutes" | `PinAttemptManagerTests` (`lockoutLadder`, `durations`), `LogInViewModelTests` (`lockoutLadderReadings`), `LoginScreenTests` (`lockoutLadderReadsOnTheScreen`: the modal reads "4 minutes", "29 minutes", "59 minutes" and "23 hours") |  |
| `LockoutLadderUITests.testFourthLockoutLastsAnHour` | The fourth rung locks for an hour and reads "59 minutes" | `PinAttemptManagerTests` (`lockoutLadder`, `durations`), `LogInViewModelTests` (`lockoutLadderReadings`), `LoginScreenTests` (`lockoutLadderReadsOnTheScreen`: the modal reads "4 minutes", "29 minutes", "59 minutes" and "23 hours") |  |
| `LockoutLadderUITests.testFifthLockoutLastsADay` | The fifth rung locks for a day and reads "23 hours" | `PinAttemptManagerTests` (`lockoutLadder`, `durations`), `LogInViewModelTests` (`lockoutLadderReadings`), `LoginScreenTests` (`lockoutLadderReadsOnTheScreen`: the modal reads "4 minutes", "29 minutes", "59 minutes" and "23 hours") |  |
| `NavigationUITests.test_app_launches_and_shows_initial_screen` | A new install opens on Welcome | `GetStartDestinationUseCaseTests` (`firstTimeUser`), `NavigationTests` (`onboardingBackStack`), `WelcomeScreenTests` (`firstScreenOfANewInstall`: the title and Set up) |  |
| `NavigationUITests.test_bottom_navigation_switches_between_tabs` | The tabs switch, and the selected one is the one shown | `MainScreensTests` (`tabs`), `BottomNavigationLayoutTests`, `BottomNavigationScreenTests` (`fourTabsOneFilled`: the glyph of the current tab is the filled one, `selectedTraitIsOnTheCurrentTab`: the current tab alone reads as selected to VoiceOver, `tapSwitchesTabs`, `badgeIsOnChatsOnly`, `stepsAsideForAModal`) | That the content shown follows the current tab: a `switch` over `MainTabView`'s own `@State` |
| `NavigationUITests.test_welcome_screen_navigates_to_pin_setup` | Welcome's button opens PIN setup | `NavigationTests` (`welcomeScreenNavigatesToPinSetup`), `WelcomeScreenTests` (`setUpLeadsToPinSetup`: Set up sends `pinCodeSetUp`), `PinSetupScreenTests` (`firstStep`: the ten keys by their tags) |  |
| `NavigationUITests.test_back_navigation_works_correctly` | The terms opened from Settings go back to Settings | `NavigationTests` (`backNavigationWorksCorrectly`, `settingsScreens`), `TermsViewScreenTests` (`titleAndSubtitle`, `arrowGoesBack`, `hidesTheBar`) |  |
| `OnboardingUITests.testOnboardingLeadsFromWelcomeToHome` | Welcome, PIN, biometrics skipped, name, terms, Home on the Chats tab; Next waits for a name, Finish for the agreement | `NavigationTests` (`onboardingBackStack`), `PinSetupViewModelTests` (`completeFlow`), `AboutYouContentTests` (`canContinue`), `AboutYouViewModelTests` (`completeFlow`), `TermsAndConditionsViewModelTests` (`completeWithoutTerms`, `completeSucceeds`), `TermsScreenTests` (`finishWaitsForTheAgreement`, `agreementTurnsFinishOn`, `finishOpensHome`, `failedSessionStartOpensLogin`), `BottomNavigationScreenTests` (`opensOnChats`: Home opens on the Chats tab, selected), `AboutYouScreenTests` (`nextWaitsForAName`, `typedNameTurnsNextOn`, `storedProfileMovesOn`), `BiometricsScreenTests` (`maybeLaterGoesOnWithoutBiometrics`), `PinSetupScreenTests` (`sixDigitsMoveToTheConfirmation`, `confirmedPinMovesOn`, `mismatchStartsOver`) |  |
| `OnboardingUITests.testRestoreFromFileGoesThroughThePinToTheRestoreScreen` | The restore choice, the file option, PIN setup, then the restore screen, past the profile steps | `WelcomeRestoreViewModelTests` (`choiceOpensAndCloses`, `chosenModeGoesToThePinSetup`), `NavigationTests` (`pinToRestore`), `RestoreFileViewModelTests`, `WelcomeScreenTests` (`restoreChoiceOpens`, `fileChoiceGoesThroughThePinSetup`), `RestoreFileScreenTests` (`choosingComesFirst`: Choose backup file is the one control, `chooseFileAsksForThePicker`, `fileChosenAsksForThePassphrase`, `noBarAndNoEdgeSwipe`) |  |
| `OnboardingUITests.testRestoreFromTransferGoesThroughThePinToTheTransferScreen` | The transfer option goes through PIN setup to the transfer screen | `WelcomeRestoreViewModelTests` (`chosenModeGoesToThePinSetup`), `NavigationTests` (`pinToRestore`), `RestoreTransferViewModelTests`, `WelcomeScreenTests` (`transferChoiceGoesThroughThePinSetup`), `RestoreTransferScreenTests` (`debugBuildHasThePasteField` and `useCodeStartsTheTransfer` in a debug build, `releaseBuildHasNoPasteField` in a release build, `scanning`, `digitsShowForTheOldPhone`) | That the paste field takes typed text: its text is the screen's own `@State`, so `useCodeStartsTheTransfer` hands over the empty field |
| `OnboardingUITests.testPinSetupHasNoWayBack` | The edge swipe leaves PIN setup on screen | `PinSetupScreenTests` (`noWayBack`: the back button and the bar are hidden, which turns off the edge swipe), `TermsScreenTests` (`noWayBack`), `AboutYouScreenTests` (`noWayBack`), `BiometricsScreenTests` (`noWayBack`) | The edge swipe itself, a touch of the navigation controller of a running app |
| `OnboardingUITests.testRelaunchAfterOnboardingAsksForThePin` | A finished onboarding opens on Login at the next launch | `GetStartDestinationUseCaseTests` (`returningUser`), `WelcomeRestoreViewModelTests` (`setUpInstallOpensLogin`), `NavigationTests` (`welcomeToLogin`), `WelcomeScreenTests` (`setUpOnAFinishedInstallLeadsToLogin`), `LoginScreenTests` (`asksForThePasscode`) |  |
| `ReplyUITests.testSwipingAMessageRepliesToItWithAQuote` | The swipe puts the quote in the bar, sending stores the reply with the quote, the bar goes, a tap on the quote jumps | `SwipeToReplyTests` (`repliesPastTheThreshold`), `ChatViewModelReplyTests` (`startReplyQuotesTheMessage`, `textSendCarriesTheReply`, `eachQuoteTapBumpsTheJumpTicket`), `ChatRowsTests`, `ReplyScreenTests` (`barShowsTheQuote`, `barLivesUntilTheSend`, `swipeIsArmedOnlyWhereARepliesCanGo`) | The finger on the running list, and the tap on the quote that jumps |
| `ReplyUITests.testSwipingFromTheEmptySideOfAnOwnMessageRepliesToIt` | A swipe that starts beside a short own bubble replies | `SwipeToReplyTests` (`repliesPastTheThreshold`: the drag state machine takes any start), `ReplyScreenTests` (`rowTakesTheTouch`: the row has a rectangle content shape, so the empty side takes the drag) | The hit test of the real list, where a finger meets the row |
| `ReplyUITests.testTheCancelButtonDropsTheReply` | The bar's X drops the reply and sends nothing | `ChatViewModelReplyTests` (`startReplyIgnoresAMissingMessage`: `cancelReply` drops the reply), `ReplyScreenTests` (`xDropsTheReply`: the X drops the reply, keeps the draft and sends nothing, `barShowsTheQuote`: the X is the bar's one control) |  |
| `SearchUITests.testSearchingAConversationCountsAndStepsThroughTheMatches` | The menu's Search replaces the header and the composer, the query ignores case, counts and steps, says "no results", and closing brings the composer back | `ChatViewModelSearchTests`, `ChatSearchTests` (`theQueryFieldDoesNotCapitalise`), `ChatMenuSearchUiTests`, `SearchScreenTests` (`queryIsNotCapitalised`, `positionStepsThroughTheMatches`, `noResultsAndClear`, `closeLeavesTheSearch`) | That the header and the composer give way to each other on the chat screen (`ChatScreen` is not drawn in a test) |
| `SettingsUITests.testBackgroundDeliveryStaysOffAfterARelaunch` | The switch is on after onboarding, and off after a relaunch | `SettingsViewModelTests` (`backgroundDeliveryOnByDefault`, `turnsBackgroundDeliveryOff`), `BackgroundDeliverySettingUseCasesTests` (`handsTheSwitchToTheRegistration`), `PushStateStoreTests`, `SettingsScreenTests` (`backgroundDeliverySwitch`: On, Off after a tap, and the write; `backgroundDeliveryUnavailable`) | The relaunch: the push state of the app group in a running app |
| `SettingsUITests.testCreateBackupOpensFromSettings` | "Create backup file" opens its screen | `NavigationTests` (`backupScreens`), `CreateBackupViewModelTests`, `SettingsScreenTests` (`rowsOpenTheirScreens`: Create backup and Transfer call the shell), `CreateBackupScreenTests` (`opensOnTheForm`, `emptyFormIsRefused`, `backGoesBack`) |  |
| `SettingsUITests.testBackupReminderStaysAfterARelaunch` | Monthly by default, weekly once picked, weekly after a relaunch | `BackupReminderViewModelTests` (`appearReadsAndStartsTheCount`, `choosingSaves`, `choiceSurvivesANewViewModel`), `SettingsScreenTests` (`reminderRowFollowsTheChoice`: Monthly, then Weekly once the sheet's choice is made) | The relaunch of a running app |
| `SettingsUITests.testStorageOpensFromSettingsAndGoesBack` | Storage opens from Settings and goes back | `NavigationTests` (`storageScreens`), `SettingsViewModelTests` (`emitsNavigationEvents`), `StorageViewModelTests`, `SettingsScreenTests` (`storageRowOpensStorage`), `StorageScreenTests` (`actionsComeWithTheUsage`, `chatRowOpensTheChat`, `arrowGoesBack`) |  |
| `SettingsUITests.testPickedLanguageStaysAfterARelaunch` | The language picked shows at once and on the next launch's login | `SettingsViewModelTests` (`appliesNewLanguage`), `LanguageRepositoryImplTests` (`currentLanguageIsSaved`, `currentLanguageAfterSet`), `LanguageOverrideTests`, `LocaleManagerTests`, `SettingsScreenTests` (`languagePickerRelabelsTheRow`: the row shows the language picked, and the use case is called with it) | The whole app turning Serbian at once, and the relaunch |
| `ShareToNyxUITests.test_staged_share_opens_share_to_after_the_pin_and_goes_into_the_picked_chat` | A staged share opens "Share to" after the PIN, and the picked chat opens with the text | `ShareShellTests` (`shareWaitsForTheUnlock`), `ShareStackTests` (`opensOnTopWithoutPopping`), `StagedShareIntakeTests` (`takenOnce`), `ShareTargetViewModelTests` (`handsTheShareToTheChosenChat`), `ShareTargetScreenTests` (`titleAndTargets`, `pickHandsTheShareOver`), `SharedInComposerTests` (`sharedTextLandsInTheField`: the shared line is the composer's text and Send is offered) | The share extension and the system's share sheet, which are another process |
| `ShareToNyxUITests.test_back_from_share_to_drops_the_share` | Back from "Share to" drops the share and leaves Home | `ShareTargetViewModelTests` (`dropsTheShareOnCancel`, `clearedWithoutAChoice`), `ShareStackTests` (`backLeavesThePicker`), `ShareShellTests` (`cancelledShareOpensNothing`), `ShareTargetScreenTests` (`backDropsTheShare`) |  |
| `WhistlesDirectoryUITests.testDirectoryOpensAVerifiedOrganisationAndConfirmsItsLink` | Both organisations, the badge on the verified one only, "Not accepting whistles", the detail, the website's confirmation | `OrgDirectoryViewModelTests` (`listsEveryOrganisation`, `flagsAnInactiveOrganisation`, `opensTheDetail`), `OrgDetailViewModelTests` (`mapsTheCachedEntry`, `holdsALinkForConfirmation`, `dropsTheDismissedLink`), `WhistleScreenModelTests` (`orgListItem`, `detailLines`), `WhistleComponentTests` (`confirmationInputs`), `DirectoryScreenTests` (`badgeIsOnTheVerifiedRowOnly`, `closedRowSaysSo`, `tapOpensTheDetail`), `OrgDetailScreenTests` (`verifiedOrganisation`, `websiteAsksFirst`) | The one label VoiceOver reads for a row: the tree holds the parts the row combines (the badge and its label), not the combined text |
| `WhistlesDirectoryUITests.testSearchFindsAnUnverifiedOrganisation` | The search narrows the list, and the unverified organisation's start button is disabled | `OrgDirectoryViewModelTests` (`narrowsBySearch`), `OrgDetailViewModelTests` (`refusesAnInactiveOrganisation`, `startsAWhistle`), `DirectoryScreenTests` (`searchNarrowsTheList`, `noMatchesIsSaidAloud`), `OrgDetailScreenTests` (`unverifiedClosedOrganisation`: Not verified, the reason, and the start button off, `startButtonStartsAWhistle`) |  |

## Platform differences

Each entry: what Android does, what iOS does instead, and why.

- **Group call rows.** As on Android, a group's thread holds a row per call by its start:
  answered when this device got into it, missed otherwise, "In progress" for the call the strip
  offers, with a tap that joins it, and the length from the last join. A call still open that the
  strip does not offer says neither answered nor missed. A length is left out when the call's end
  lies further from its start than a room lives, as that is when an unended call was swept. A call
  older than the oldest message held waits for the page of its time, 1:1 calls too. iOS keeps the
  pill of its 1:1 rows, with the time of the call, and minutes past an hour.
- **Light mode.** Android picks `NyxDarkColors` or `NyxLightColors` from `ThemeMode` and
  provides them through `LocalNyxColors`; iOS puts the same two palettes in the environment
  (`NyxTheme`, `@Environment(\.nyxTheme)`), and `nyxTheme(_:)` also sets `preferredColorScheme`, so
  the status bar, the keyboard and system sheets follow it, as `ApplyWindowTheme` moves Android's
  bars. Dark is the default and System follows the phone. The choice is `ThemeModeStore` over
  the secure preferences, read once when the container makes it so the first frame is right; it
  travels in a backup under `theme_mode` (a restore takes only a name of ours, and undoing one
  resets the store) and a device wipe resets it. Onboarding goes PIN, privacy level, appearance, biometrics
  (`PostPinRoute.privacyLevelSetup`, `ScreenNavigation.privacyLevelDone`, `ScreenNavigation.appearanceDone`), and Settings has the same
  cards in a section between Privacy and Language. **Differences:** Android's repository and use
  cases are one store here, `AppearanceViewModel` reading it; the Android class `NyxColors` is
  `NyxPalette` (`NyxColors` is `Color.kt`); `Buttons.kt` was removed on Android and its iOS
  counterpart with it, and `TextButton` is in `Support/MaterialButton.swift`. The launch screen is
  black on every phone (`UILaunchScreen` names the `LaunchBackground` colour, one black for every
  appearance, and no `UIUserInterfaceStyle` pins the app dark); Android's window background, system
  bar and notification accent have no iOS counterpart (`SecureDialogWindowAppearanceTest`,
  `NotificationAccentTest`). The setup screen keeps Continue at the foot of the screen, as the
  other onboarding steps do, where Android's scrolling column puts it under the cards. The
  highlight of a people search match is `mist`, which reads weakly on the light palette.
- **Note to self.** A local chat with yourself, `ConversationType.noteToSelf`, one per
  account, made on the first open (`MessageRepositoryImpl.getOrCreateNoteToSelf`, which finds the
  note whether it is hidden or not, so hiding it never leads to a second one; a hidden note opened
  from the chooser asks the secret code first, see Hidden chats). Its messages are stored SENT
  and never packed, sent or advertised, so nothing reaches the send path or the mediator; its
  attachments are prepared by the transfer layer's local pass and never uploaded
  (`TransferManager`'s `local`). It is pinned first in the Chats tab, found by the search, kept out
  of the contact and group sync, and goes into the backup like any other chat. Its header, the
  avatar (`NoteToSelfAvatar`) and the row are drawn from the app's tokens. The Android tests that
  need a platform seam iOS has no counterpart of (`OpenNoteToSelfUseCaseTest`, the
  `SendAttachmentsUseCaseTest` note cases) are not ported: iOS opens the
  note through the repository, and the chat's own guards cover the rest.
- **Scheduled send.** A message can be stored on the device and sent later: a long press on
  Send offers Later today, Tomorrow morning and a picked date and time, in a direct chat or a
  group, with text or attachments, never in a whistle thread or the note. The row is stored
  `SCHEDULED` with `scheduled_at` (a column of `AppDatabaseSchema` since Room 23, replaced, not migrated) and shows a
  clock and "Sends today at 17:00"; a tap opens its menu (edit text, change time, send now, delete).
  The schedule is held to the same rules on both platforms (`ScheduleRules`), and a due message
  goes through a compare-and-set claim that moves it to SENDING (`claimScheduled`), so a send now
  and the timer cannot both send it. A scheduled row is kept out of the backup export, the
  removable-media list and the outbox of failed messages (a failed one keeps its time until it is retried).
  **Difference:** Android wakes with an exact alarm, a receiver and a worker, so a message goes with
  the app closed. iOS has no such alarm and no background task is used: `RunScheduledSendUseCase`
  waits, in 30 s slices, for the next time while the app runs, and does a pass at launch, at unlock
  and each time the app comes to the foreground, through the lifecycle hooks the storage work
  already has (`StorageWorkViewModel.start()`). A message whose time passes with the app
  suspended or locked goes at the next of those, and until then the bubble says "Will send when you
  unlock". A duress wipe needs no cancel, as no alarm is armed and the database goes with it.

- **Offline.** The strip's wording follows the socket, and the system's network status only
  picks the words (waiting for the network, or connecting): `ObserveConnectionIndicatorUseCase`
  shows it after `connectionStripDelay` (3 s; at once when it is worded by the notice of a wait for
  Tor, which has waited longer), hides it at once on a reconnect and shows nothing
  while the account is superseded or the session is closed. Android's two banners are the one
  `WhistleBanner` strip on iOS. `RequireConnectionUseCase` waits `networkActionGrace` (1.5 s) for an
  authenticating socket before an action that needs it (download, create or accept a group, send a
  group invite, a QR code, accepting an invitation) refuses with `errorNeedsConnection`; its error
  is `AppError.actionFailed`, which carries its own message key. A first send that finds the socket
  down stays `sending` (`MessageRepositoryImpl.holdOrFail`, in memory only), which the stale pass
  of a sweep leaves to the replay, and the first sweep of a process settles whatever a dead process
  left; `RetryFailedMessagesUseCase` replays held rows from
  `sending` and failed rows together, oldest first. The whistle open has no connect wait on iOS, so
  Android's grace there has no counterpart. Chats, search and downloaded media read the local
  database and need nothing; Tor mode shares the same socket and the same paths.
- **Landscape.** There is no separate landscape design: `ScrollingScreenColumn` scrolls a
  screen taller than the window and is never shorter than it, so a `Spacer` still pushes the actions
  down while everything fits, and runs at most `NyxDimensions.contentMaxWidth` (600) wide, centred.
  Welcome, Biometrics, About you, Terms, Superseded, Hidden code and the fingerprint login use it.
  The PIN screens (`PinEntryBody`, which PIN setup, the duress PIN, the login and the step-up prompt share) scroll as a whole in the compact vertical
  size class, where the keypad is at its smallest key and the title keeps its own height;
  upright, the title still scrolls in the room the keypad leaves. `BottomDialog` caps its panel at
  600 and scrolls its content (`BottomSheetModal` keeps the title and scrolls under it); a sheet
  with a list of its own passes `scrolls: false`, and the group members list gives up height
  before "Add members" does. The QR scan tab scrolls and its camera square stops at 600; Settings
  is capped and centred. Rotation keeps every view model: SwiftUI keeps the `@State` that holds it.
- **Reactions and edits.** Both travel as control frames through the control outbox
  (see Control frames): the frame is built at the flush from the rows as they stand, edits before
  reactions before the timer, five attempts in a process and 31 days at most. A person holds one
  reaction to a message; a removal keeps the row with no emoji so that an older frame cannot bring
  it back. A reaction or edit that arrives before its message is parked (200 for each sender and
  chat, 64 KiB, 31 days). Whistle threads, the note to self and closed chats take neither, and a
  message can be edited only under the DID we sent it with. A delete for everyone now stamps
  `deleted_at` and drops the reactions and outbox rows of the message, so a delete wins over any
  edit or reaction. Android has no edit time limit since its edit window was removed, and nor has
  iOS: the "Edited" mark is the counterweight and the earlier text is not kept.
  The picker and Edit are in the selection mode, as on Android: a long press on a bubble selects
  it, the picker stands above the action bar while exactly one message that takes a reaction is
  selected, and Edit is a button of the bar for exactly one text of ours
  (`MessageSelectionRules.reactionTarget`, `editTarget`). A long press on an attachment tile
  selects its message too and keeps the pressed item: Save and Share follow Forward in the bar for
  that item, or for the only exportable one of the message (`exportTarget`), as far as its export
  menu lists them, and run the menu's own path.
  `L10nKey` and the string catalogue gained the ten strings of the commit.

- **Welcome on a small phone.** The page follows the safe area instead of the fixed 53 and 80
  points, with tighter gaps, a 260 point carousel of 64 point rows with 56 point avatars, names on
  one line and no delivered tick (the app shows no message status glyphs), as Android's `35b7ad49`.
  `WelcomeLayoutTests` pins that the page needs no more than 720 points of height at 360 points of
  width, which puts "Set up" on screen without a scroll.

- **Certificate pinning.** Android pins in OkHttp (`CertificatePinningConfig.kt`) and does not
  enforce the pins in debug builds; its debug builds also allow cleartext and user-added CAs.
  iOS pins the same SPKI hashes twice, in every build, debug included, so a debugging proxy cannot
  intercept the pinned hosts: through ATS `NSPinnedDomains` in `App/Info.plist`, and in the pinned
  session's delegate (`ServerTrustPinning`), which keeps the system's chain and hostname checks
  and then requires a pinned key in the chain, as OkHttp's `CertificatePinner` does.
  `NetworkConfig.shouldEnableCertificatePinning()` is true in every build. The mediator is
  the mediator host, pinned to the four Let's Encrypt roots (ISRG Root X1 and X2, Root YE and
  Root YR), roots only and never an intermediate, which Let's Encrypt rotates; the exact host,
  with `includeSubdomains` false, so no other name takes the pins. No other host is pinned or
  reachable: the old storage host and its six Google Trust Services pins are gone with the
  `gcs` transport (see Pre-launch security items). The one pinned host is an exact name, so ATS
  needs no wildcard stand-in and the delegate's match is OkHttp's
  `CertificatePinner.findMatchingPins`: `CertificatePinner.matches(_:pattern:)`, which takes the
  `*.` and `**.` wildcards and compares the lower-case host and pattern by UTF-16 code units.
  `ATSPinParityTests` holds the two to the same hosts and keys. The pins are read once, as the
  session is built: pins not valid at that time are left out, a host with none left is not pinned
  and gets a security line, and pins within 30 days of their expiry are logged, as Android's
  `NetworkModule` does. OkHttp lets a host that no pin names through; the app's WebSocket session
  does not, and Android's `MediatorDialPolicy` now refuses the same (`PinnedSession.refusal(for:)`,
  `MediatorDialPolicyTests`): a socket whose scheme is not `wss`, or whose host no pin names,
  fails at once with nothing dialled and a security line that names the host and the reason, never
  the path or the query, so a mediator URL whose host lost its pins, or one spelled `ws://`, never
  connects unpinned (`PinnedSessionTests`). The blob client pins the mediator host alone (`CertificatePins.blobHostConfigs`), which is
  where the relay is.
- **Mediator service endpoint.** Android takes the endpoint of the DID services it mints (a
  group, an invitation, a whistle, a QR scan) from `MediatorEndpointRepository`
  (`GetMediatorServiceEndpointUseCase`), the https origin of the mediator's WebSocket URL, where
  the code used to hold the mediator URL as a literal in each repository. iOS builds it the same
  way, from `MediatorOriginConfig`, which the pinned blob client and the directory and logo fetches
  already read. A
  build with no mediator configured has no origin: the group, whistle and invitation flows then
  fail with an error before any DID is minted, stored or sent, and the QR scan shows
  "Failed to generate DID: Mediator origin is not configured".
- **Strings.** Android keeps its strings in `values*/strings*.xml` and `plurals.xml`; iOS
  generates `Localizable.xcstrings` from them with `scripts/l10n/android_to_xcstrings.py`, keyed
  by the Android resource names, so a change lands in Android first and is converted. The few
  texts that are untrue on iOS are worded for iOS in `scripts/l10n/ios_overrides.json`, which the
  script lays over Android's under the same keys (see Settings copy). Android's
  `values-sr` (Latin script) is `sr-Latn` on iOS and `values-zh` is `zh-Hans`, because Apple names
  the script; so a device set to Serbian in Cyrillic, or to Traditional Chinese, gets English from
  the system match, where Android shows `values-sr` or `values-zh`. The in-app picker reaches both.
- **Arabic and Persian.** `values-ar` and `values-fa` are `ar` and `fa`, both right-to-left. The
  catalog gives Arabic the six CLDR categories and Persian two. The iOS wording in
  `ios_overrides.json` and `ios_additions.json` has both too (the pin lines of `ios_additions.json`
  take Android's `pin_*` texts). The PIN keypad is forced left to right, as Android's
  `PinKeyboard` is, and the dots follow the layout.
- **Plural categories.** Android lists the categories each translator wrote; iOS has exactly the
  CLDR categories of each language. A missing one (`many` in es, fr, it and pt, for four of the
  seven plurals) takes the text of `other`, which is what Android shows for it; Android's Serbian
  `many`, which CLDR Serbian never picks, is dropped.
- **Number formatting.** A plain string formats its arguments as Android's `getString` does, with
  no digit grouping (`16000`). A plural's count formats in the language's locale, because the
  plural rules come from it, so it is grouped (`1 234` in Russian) where Android writes `1234`.
- **In-app language.** Android sets it with `AppCompatDelegate.setApplicationLocales` and keeps the
  code under `language_code`; iOS keeps it under `language_code` in the app group's defaults
  (`Localizer`), and every lookup reads it, so the notification service extension speaks the
  app's language and a SwiftUI view that reads a string redraws when it changes, without a
  restart.
- **Usage strings.** Android asks for the camera and the microphone with a rationale text on the
  screen that needs it (`camera_permission_message` for a photo,
  `attachment_voice_permission_message` for a voice message, `qr_scan_camera_permission_denied` on
  the QR scanner). iOS shows one system prompt per permission, whatever the use, so
  `NSCameraUsageDescription` names photos, videos and QR codes and `NSMicrophoneUsageDescription`
  voice messages and the sound of videos. No Android string says as much, so these, like the Face
  ID and photo library texts (Android needs no runtime permission for either), are English only
  until translated.
- **Camera permission.** Android's `checkSelfPermission` answers granted or denied, and the
  scanner asks for the camera with `rememberLauncherForActivityResult`. AVFoundation also says
  whether the user was asked (`notDetermined`) and whether a profile restricts the camera
  (`restricted`); `QrScanRepositoryImpl` answers both as `denied`, so the domain sees the two
  states Android's repository answers, and the scanning screen makes the request and reads the
  system's state itself.
- **QR rendering.** Android renders with ZXing (`QRCodeWriter` through `BarcodeEncoder`); iOS
  with Core Image's `CIQRCodeGenerator`. The content's UTF-8 bytes, error correction level L, the
  four-module quiet zone, the 1600-pixel side, black on white and the layout (the largest whole
  number of pixels a module that fits the side asked for, so the image is the code's width when the
  side is smaller) are the same. Core Image picks the version, mask and segments itself, so the module
  pattern can differ from ZXing's for the same content. Android passes `CHARACTER_SET=UTF-8`, so
  ZXing writes byte content behind a 12-bit ECI designator (mode `0111`, value 26); Core Image
  writes none: decoded, its first mode indicator is `0100`, bytes (`writes byte content without
  an ECI designator`). Scanners read both as the same text: Apple's detector reads ZXing's code
  with its designator (`reads ZXing's code with its ECI designator back as the same text`, over
  a module matrix ZXing 3.5.4 wrote), and ZXing 3.5.4's decoder reads Core Image's code of the
  invite payload, Cyrillic and emoji included, as UTF-8 (checked by hand with ZXing's
  `QRCodeReader`; reading it with Android's ML Kit scanner is on the device checklist, plan
  R14). What fits is ZXing's: `QrCodeGenerator` counts the bits ZXing's single segment needs
  (numeric, alphanumeric, or UTF-8 bytes behind the designator) and refuses content over the
  10208 data bits of version 40 at level H, 1272 bytes, 3057 digits or 1852 alphanumeric
  characters, though Core Image fits 1273 bytes and splits mixed content into segments;
  `QrCodeGeneratorTests` pins each boundary on both sides with lengths read off ZXing itself. ZXing's failures keep their text (`Found
  empty contents`, `Data too big`, `Requested dimensions are too small`); an image whose pixel
  count would not fit Android's 32-bit bitmap fails with `Requested dimensions are too large`,
  where Android runs out of memory.
- **Design tokens.** Android's theme (`ui/theme/Color.kt`, `Dimensions.kt`, `Type.kt`, `Theme.kt`)
  is the source: `scripts/tokens/gen_tokens.py` generates the Swift tokens from it under the same
  names in lowerCamelCase, with ARGB colours, one point per dp and one point per sp. Colours come in
  two palettes, dark and light: `NyxPalette.dark` and `.light` hold the colours of
  `NyxColors.kt` (Android's class `NyxColors`, which iOS calls `NyxPalette` as `NyxColors` is
  `Color.kt` here), and `NyxColorScheme.dark` and `.light` the Material 3 scheme over each. A view
  reads both from `@Environment(\.nyxTheme)` (`theme.colors`, `theme.colorScheme`), which
  `nyxTheme(_:)` sets from the chosen `ThemeMode`; with none set it is dark. The colour scheme
  carries the slots of `materialScheme()` in `Theme.kt`, each a colour of the palette or one
  worked out from it with `solid` (screens read `error`, `errorContainer` and `onSurfaceVariant`). The typography slots `Type.kt`
  leaves out (`displaySmall`, `headlineSmall`, `labelMedium`, `labelSmall`) are Material's Roboto
  defaults on Android and have no iOS token. No screen writes a colour of its own any more: since U35 every colour a screen draws is
  a field of the palette or a slot of the scheme, and `NoLiteralColorsTests` fails on a literal
  colour or a colour of the old dark-only tokens outside `Tokens/`. Two UIKit surfaces, the camera
  and the video viewer, keep `UIColor.black` behind their picture, as Android's camera screens do.
- **Fonts.** iOS bundles the same eight TTFs (Bricolage Grotesque and Inter, SIL Open Font License
  1.1) with the licence of each family in `Resources/Licenses`, and registers them at runtime. A
  text style picks its face from the faces `Type.kt` declares, by Compose's weight rule. Where
  Android emboldens a lighter face synthetically (a weight of 600 or more and at least 200 above
  the face, as Android 9 and later decide it), iOS draws the family's bold face instead; 600 over a
  500 face draws that face as it is. Android 8 also emboldens 600 over 500 (it adds 300 to the
  face's weight), which iOS does not follow. `FontFamily.Default` is Roboto on Android and the
  system font (SF Pro) on iOS.
- **Text metrics.** Compose sets the line box to the style's line height; `nyxTextStyle(_:)` adds the
  difference to the font's own line height as line spacing, which SwiftUI puts between lines only.
  It only adds space, so a style whose line height is below the font's own keeps the font's:
  Bricolage Grotesque's line is 1.2 em, and `displayLarge` (48/56) and `displayMedium` (36/40)
  draw lines of 57.6 and 43.2 points, 1.6 and 3.2 points taller than on Android, which a wrapped
  title adds up line by line. `TokenParityTests` lists these styles, so a new tight style fails it
  until it is noted here. Among the component styles the PIN key (Bricolage Grotesque 28 on a 24
  point line), the PIN dot (Inter 32 on 24), the unread count (Bricolage Grotesque 12 on 12), the
  recent contacts' "Recent" (Inter Light 14 on 16) and the create-group sheet's initials and title
  (Bricolage Grotesque 30 and 24 on `bodyLarge`'s 24) ask for a line tighter than their font's,
  which `ComponentTextStyleTests` lists the same way. None of the first three changes the layout,
  nor do the initials: the key, the badge and the initials draw in a frame of fixed height, and
  the PIN row is held to the 24 point line; "Recent" stands about a point taller, and the sheet's
  title 4.8 points. The Chats tab's titles, which keep `bodyLarge`'s 24
  point line under Bricolage Grotesque 24 (the empty state's, and the small title of the tab's header)
  and 36 (the large one), draw lines of 28.8 and 43.2 points where Android's are 24; the empty state's subtitle stands 4.8 points lower than on
  Android. A generated avatar's initials, at 0.4 of the tile,
  are tight the same way on a tile over 50 points, inside a fixed tile too.
  Android scales sp with the font size setting; `nyxTextStyle(_:)` scales size, letter spacing and
  line height with Dynamic Type, relative to the body style.
- **Logging.** Android writes to logcat under a tag per class (`TaggedLogger`); iOS writes to the
  unified log under the subsystem `com.nyx.nyxchat` and a category per area (`NyxLog.Category`:
  `app`, `keys`, `lock`, `persistence`, `navia`, `network`, `websocket`, `push`, `attachments`,
  `chat`, `contacts`, `groups`, `whistles`, `onboarding`, `settings`, `l10n`). Security events go
  to `SECURITY_<category>` and timings to `PERF_<category>`, as Android's `SECURITY_<tag>` and
  `PERF_<tag>`. Levels: verbose and debug are the unified log's debug, info its info, warning its
  default level and error its error. The same levels write in each build (verbose, debug, info and
  timings in debug builds only), and a release build never builds the message of a level that is
  off, where Android builds the string and drops it.
- **Log privacy.** Logcat shows the text of a warning, an error or a security event in a release
  build. The unified log keeps those lines, but `NyxLog` writes each one as a single `.private`
  value, so a log read off the device shows `<private>` for its text unless private data logging
  is turned on for the device; its time, level and category stay readable.
- **Errors in the log.** Android hands the `Throwable` to `Log` in a debug build, with its stack
  trace and its message unsanitized, and folds `describeThrowable` into the line in a release build.
  iOS folds `LogSanitizer.describeError` into the line, sanitized, in every build; a Swift error
  has no stack trace. The name is the error's type name (an `AppError` writes its Android class
  name, `NetworkError`), and the message is text someone wrote, as a throwable's `message` is: an
  `AppError`'s message, a `LocalizedError`'s description, or the description of an error whose
  type writes one. An error with no description of its own writes only its case name
  (`unwrapFailed`), as Swift would otherwise reflect its associated values and stored properties,
  bytes of a key or a nonce among them. Android writes a timing line as it is; iOS sanitizes it
  too.
- **Log redaction.** The patterns are Android's, rule for rule and in the same order, run by ICU
  through `NSRegularExpression`. Android's tests run them on the JVM's `java.util.regex`; every one
  of their cases gives the same result on iOS. iOS runs one rule more, first: a byte array written
  in decimal (`[12, 200, 3, …]`), of eight elements or more or left open by the cut, is redacted,
  since Swift writes a `[UInt8]` that way where Kotlin writes a `ByteArray` as `[B@1b6d3586`. The
  4,000 limit counts UTF-16 code units, as Android's `String.length` does, and a cut that would
  split a surrogate pair drops its first half too, where Android keeps a lone surrogate.
- **Database library.** Android writes its database with Room over sqlcipher-android 4.12.0: DAOs
  generated from annotations, the schema exported to JSON. iOS uses GRDB 7.12.0, vendored, over
  SQLCipher 4.20.0, and writes the schema as SQL: `AppDatabaseSchema` is Room's `createSql`, and
  `SchemaParityTests` checks a database against Room's export. Both keep SQLCipher 4's default
  settings and key a connection with the 32 passphrase bytes as they are (`sqlite3_key`); a file is
  not meant to move between the platforms.
- **SQLCipher build.** sqlcipher-android brings its own SQLite in the AAR's native libraries. iOS
  links SQLCipher's XCFramework through the vendored GRDB, built with `SQLITE_HAS_CODEC`, and no
  target links the system `libsqlite3`. Before a connection is keyed, `PRAGMA cipher_version` must
  report a version, twice: GRDB's own check refuses a connection without one (`SQLITE_MISUSE`),
  and `NyxDatabase` then refuses one without a version or with an empty one
  (`NyxDatabaseError.notSQLCipher`). A connection bound to another SQLite fails closed instead of
  writing the file in the clear. The Navia static library exports a plain SQLite's `sqlite3_*`
  symbols of its own (278 in each slice of `navia_coreFFI.xcframework`), which the app links
  beside SQLCipher. The linker binds every `sqlite3_*` call of the binary, SQLx's too, to
  SQLCipher's dynamic framework and leaves Navia's `sqlite3.o` out, so Navia's store runs on
  SQLCipher's SQLite without a key. Were it to load that member, its functions would take the
  place of SQLCipher's for GRDB too, and every open would fail. `SQLCipherLinkingTests`, in
  NyxAppCoreTests, which links every module as the app does, holds a binary to it:
  `sqlite3_open_v2` comes from SQLCipher's framework, `NyxDatabase` opens on SQLCipher and
  writes an encrypted file, and Navia's store round-trips beside it.
- **Schema version.** Room keeps its schema version (37) in `PRAGMA user_version` and its identity
  hash in `room_master_table`. iOS keeps its own version, 8, in `PRAGMA user_version`, and no
  identity hash: `SchemaParityTests` stands in for it. A file at a version with no migration fails
  the open and stays as it is, as with Room.
- **Database passphrase lifetime.** Android's `SupportOpenHelperFactory` clears its passphrase
  after the first open. `NyxDatabase` opens all of its connections in `open`, but a GRDB pool opens
  a new reader in place of one it discards, and SQLCipher needs the key on each, so `NyxDatabase`
  keeps the passphrase, in one `SecretBytes` it owns, until it closes or is released, and wipes it
  then; an open that fails wipes it at once. Each connection is keyed from that buffer, without a
  copy.
- **Database file protection.** Android's database is in app-private storage, readable whenever
  the app runs. iOS gives the directory and the files `completeUnlessOpen`: a file opened while the
  device was unlocked stays readable after it locks, and no file can be opened while it is locked,
  not even one the process already has open, so a connection opened then fails
  (`SQLITE_CANTOPEN`). A GRDB pool opens its readers only as reads overlap, so `NyxDatabase.open`
  opens all of them (`NyxDatabase.readerCount`, GRDB's default of five) with as many reads that
  wait for each other, and caps the pool at that count, so reads beyond them wait for a reader
  instead of opening one; GRDB's `persistentReadOnlyConnections` keeps them open through memory
  warnings and the background until the database closes. The database has to be opened while the
  device is unlocked. `ReaderConnectionsTests` takes the permissions off the files to stand in for
  the lock, which the simulator does not have.
- **Transactions.** Room runs `withTransaction` on a thread it takes for the transaction; GRDB
  runs database work in synchronous closures on a connection's queue. `GRDBTransactionRunner` holds
  the writer's queue for the transaction and sends it the reads and writes of the block, which
  find the transaction through a task-local value. A task the block starts and does not wait for
  takes the transaction along: its reads and writes after the transaction ended throw
  `NyxDatabaseError.transactionEnded`. A detached task does not join it, and its writes wait for
  the transaction to end, as another thread's would on Android.
- **Observed queries.** A DAO method that returns a `Flow` is a store method that returns an
  `AsyncThrowingStream` of a GRDB `ValueObservation`. Every store, chat, group and feature alike,
  makes it through the one helper `NyxDatabase.observe(_:)` (`StoreObservation`), on the pool and
  scheduled on a task (`.task`). Each call is a stream of its own with one reader, as each
  `collect` runs its own query. The stream reads at once when it is made, where a flow reads when
  it is collected, and keeps the newest value for a reader that falls behind
  (`bufferingNewest(1)`), as Room's conflated invalidation does. Room re-runs the query after a
  write to any table it names; GRDB after a write to the columns it read, so a write to another
  column of those tables emits again on Android, with the same value, and not on iOS; no changed
  result is missed. Neither emits for a transaction that rolls back. The stream reads what is
  committed and never joins a `GRDBTransactionRunner` transaction, as a `Flow` runs once the
  transaction that changed its tables has ended. GRDB starts an observation by reading on a reader
  until it gets the writer's access, so a stream started inside a transaction holds one of the
  five readers until the transaction ends, where a Room `Flow` needs no writer to start. The
  stream ends with the error of a read, and stops when the reader's task is cancelled, when it
  stops iterating, or when the stream is released.
- **Conflict strategies.** The SQL is Room's: `REPLACE` is `INSERT OR REPLACE`, which deletes the
  row in place and its children by `ON DELETE CASCADE` on both platforms (a conversation written
  again with `insertConversation` loses its messages, a contact written again under a taken DID
  replaces the contact holding it); `IGNORE` returns the row id or -1, as `executeInsert` does;
  `@Upsert` inserts and, when the primary key or a unique index refuses, updates by the primary key
  (`upsertRow`), so a message written again keeps its attachment rows; `@Update` and `@Delete` work
  by primary key and change nothing when the row is gone, where GRDB's own `update` would throw.
  The constraint errors are GRDB's `DatabaseError` with SQLite's extended codes
  (`SQLITE_CONSTRAINT_UNIQUE`, `_PRIMARYKEY`, `_FOREIGNKEY`) where Android throws
  `SQLiteConstraintException`. A list parameter (`IN (:ids)`) becomes one named placeholder per
  value (`SQLListParameter`), and an empty list `IN ()`, an empty set, as Room expands it.
- **Integer widths.** A Kotlin `Int` column (`unread_count`, `item_index`, `width`, `height`) is a
  Swift `Int`, 64 bits wide on iOS where Kotlin's is 32. SQLite stores both alike, and no column
  the app writes comes near 32 bits.
- **Record descriptions.** nyx-android's `GroupLeaveOutboxEntity`, `GroupRosterOutboxEntity`,
  and `WhistleFeaturesEntity` are data classes whose `toString` lists every
  field, group ids, DIDs, conversation ids and features bodies among them. Their iOS records
  describe themselves as the other group entities do: `GroupLeaveOutboxRecord` and
  `GroupRosterOutboxRecord` by `queuedAt`, and `WhistleFeaturesRecord` by what it takes, without the conversation id. Every record's
  debug description is its description.
- **Hardware-bound keys.** Android keeps the PIN key of the KEK (`nyx_kek_mac_key`) in the
  Keystore (in the TEE or StrongBox where the device has one), non-exportable: the HMAC runs inside
  it and the key never reaches the app. The Secure Enclave has no symmetric keys and no HMAC, so
  iOS keeps hardware-bound P-256 keys that never leave the Secure Enclave and work only while the
  device is unlocked (`privateKeyUsage`). The master key wraps secrets (Apple's ECIES,
  `eciesEncryptionCofactorVariableIVX963SHA256AESGCM`). The PIN's key wraps nothing: each guess is
  one key agreement with a curve point hashed from the Argon2 output, and the HMAC of that shared
  secret is the answer, so no PIN key is ever in the app's memory. Android's
  `DatabaseSaltKey` and EncryptedSharedPreferences' `MasterKey` have no iOS counterpart: the Keychain
  encrypts the preferences itself, with keys bound to this device and its passcode, and the data
  keys are the vault's.
- **Simulator keys.** A simulator without a Secure Enclave wraps with a software P-256 key in the
  Keychain item `nyx_pin_se_key.simulator`, created with a `SECURITY_keys` line, and the
  biometric key store keeps the key block as a plain item `nyx_bio_keys.simulator`, with a log line
  of its own, as the simulator enforces no Keychain access control; both are compiled into
  simulator builds only (`#if targetEnvironment(simulator)`), so a device without a Secure Enclave
  throws `KeyWrapError.secureEnclaveUnavailable`. The iOS 26 simulators have a Secure Enclave, so
  the tests run on it, and the biometric store's tests read the attributes it adds through
  `KeychainItemCalls`.
- **Locked device.** Android's EncryptedSharedPreferences and Keystore keys answer whenever the
  app runs. The Keychain items here are readable only while the device is unlocked, and the vault
  file has the file protection `complete`, so an unlock, and a first read of the preferences,
  throws `KeychainError` (`errSecInteractionNotAllowed`) or a file error on a locked device;
  nothing unlocks then, as the key gate opens at a PIN. The database's own files are
  `completeUnlessOpen` and its readers are all opened by the open, so a session started while the
  device was unlocked goes on after it locks. The values a preferences instance last read are kept in memory and answer when
  the Keychain refuses, as `SharedPreferences` keeps its file, so the app lock timeout still
  answers when the device locks with the app running.
- **Shared preferences file.** `Context.getSharedPreferences` hands every caller in the process
  one object per file, so two `UserPreferences` share one map. Here each `SecurePreferences` and
  `SecurityPreferences` reads and changes the Keychain item itself, every change from the item
  as stored, under one lock all instances hold, so no instance writes back a value another has
  since changed or removed (a PIN lockout, a `clearUserData()`). Each instance keeps its own PIN
  attempts stream, as each Android `UserPreferences` keeps its own `StateFlow`.
- **Device transfer.** The protocol and the byte layout are Android's, kept by the vectors that
  nyx-android's own code wrote (`transfer_fixture.json`). The sockets are Network.framework's
  `NWListener` and `NWConnection` where Android has `ServerSocket` and `Socket`, which changes
  five things:
  - A pending `receive` cannot be withdrawn, so one `ConnectionReader` owns every receive of a
    connection, buffers what arrives and serves the readers from the buffer. The wait for the SAS
    decision watches for activity without taking a byte (`waitForActivity`), so an acknowledgement
    that arrives then is kept.
  - The end of a stream is `send(content: nil, contentContext: .finalMessage, isComplete: true)`
    and nothing else: data goes on `.defaultStream` with `isComplete: false`, as a send with
    `isComplete: true` is a FIN too, and the new phone's acknowledgement has to cross after the
    archive's end.
  - A deadline is a timer on the injected clock that fails the reader and cancels the connection,
    where Android sets `soTimeout` and `withTimeoutOrNull`; the blocking `read` and `write` of the archive streams
    run on a thread of their own, never on the cooperative pool.
  - A failed FIN makes `close()` of the archive's output throw, where Android's `close()` flushes, runs
    `runCatching { shutdownOutput() }` and so ends the stream whatever happens to the socket. The sender then fails with the transport's failure
    instead of reporting an archive it cannot say arrived.
  - `.waiting` with `ECONNREFUSED` or the DNS error -65570 (the policy refused the connection) is a
    definite failure of that address, where a socket's `connect` throws; the client goes on to the
    next address and ends with `unreachable` when every one failed. `.waiting` with `ENETDOWN`,
    `ENETUNREACH`, `EHOSTUNREACH` or `EHOSTDOWN` is not an answer: the system reports those while
    the Local Network question is on screen, so the dial keeps waiting until the connect window
    (3 s) cancels it.
  Local Network permission is iOS's own: the sender checks it before it listens
  (`NeighbourDialLocalNetworkAccess` sends a datagram to a neighbour on the LAN of the first
  address, as traffic to the phone's own address stays on loopback and raises no question, and
  incoming connections raise none either), and a refusal ends the session with `noNetwork`; a
  client's dial that the system refuses is `noNetwork` too, the other addresses of the code being
  on the same network. A first-run prompt that the user answers after the 3 s connect window ends
  the client in `unreachable`, and a second scan connects. Neither is verifiable on
  the simulator, which does not enforce the permission, so the check is one of the real-device ones
  of Before launch. `NSLocalNetworkUsageDescription` names both uses (sending the account to a new
  phone and receiving it from an old one) and is in English only: no Android string says as much,
  and the iOS wording is the catalog's own entry. The interfaces are read with `getifaddrs`, and
  those `NWPathMonitor` reports as cellular or other (a VPN included) are left out, as Android's
  `transportInterfaces` leaves out the cellular and VPN ones; a hotspot the phone serves is kept.
- **Backups.** Android's backup rules exclude every storage domain from Auto Backup and from a
  device-to-device transfer. iOS has no rules file: each store excludes its own directory from
  iCloud and computer backups as it makes it (`isExcludedFromBackup`), and `BackupRulesTests` has
  every store write in a folder of its own, then finds nothing a backup would carry, and holds the
  list of stores to every source that names a container's directory. The Keychain's items are
  `ThisDeviceOnly`, which no backup restores onto another iPhone and no transfer moves. Two things
  are backed up, where Android backs up nothing: `InstallReset`'s marker, on purpose, so a
  restore keeps the Keychain items its container goes with (see Uninstall), and the language
  picked in the app, kept in the app group's defaults, which is no secret. Whether a direct
  iPhone-to-iPhone transfer leaves the excluded directories behind, as a backup does, is on the
  device checklist.
- **Uninstall.** nyx-android ships with `android:allowBackup="false"`, so deleting the app deletes
  its Keystore keys, its vault and its preferences, and the next install starts at onboarding.
  Deleting an iOS app leaves its Keychain items behind, so `InstallReset.resetIfNewInstall()`
  runs at app start, before the container, and empties what an earlier install left when the
  container holds no marker file (`com.nyx.nyxchat.keychain-install` in Application Support): it
  deletes `db/`, `navia/` and `vault/` in the container, empties the four Keychain services
  (the keys, the biometric key block, `user_prefs` and `security_prefs`), and writes the marker, in
  that order. A file's existence can be told before the device's first unlock too, where
  `UserDefaults` reads back empty; the marker is backed up with the container, so a restore keeps
  the Keychain items the restored container goes with. A refused removal or marker write throws and
  leaves no marker, so the next start tries again, and so does a crash part-way. A vault is never
  deleted while a marker stands, and an install with a vault and no marker (an install that the
  marker's introduction found) only gets the marker. A marker beside no vault is an orphan when
  store files or a setup flag that reads true are there: the marker goes and the reset runs, since
  those stores can never be opened again; a setup flag that cannot be read wipes nothing. Android
  needs a probe of the old Keystore aliases, a wipe marker, a restart of the process and a screen
  that asks for the app's data to be cleared (`OldInstallProbe`, `WipeMarker`, `AppRestarter`,
  `ClearAppDataScreen`); iOS has no restart, since the reset runs before anything is built, and no
  screen. Old development installs leave two inert items in the retired `database_salt_prefs`
  service; erase the simulator, as nothing is live to migrate.
- **Keychain failures.** Android regenerates the database salt or the install id when its value
  does not decrypt; iOS has no salt or install id, and throws on a Keychain refusal, as Android lets
  a failing preferences read throw. A stored PIN key that does not unwrap is never replaced, since
  the KEK of the vault would change: the vault is `unverifiable`, which denies the unlock and counts
  no attempt. The preference getters
  throw on a failed read where Android's would not fail, never answering a default.
- **Writes.** Android's `apply()` writes preferences in the background and cannot fail; each
  `SecurePreferences` and `SecurityPreferences` change is written to the Keychain before it
  returns and throws when the Keychain refuses, changing nothing. Concurrent first PIN keys end up
  with the item the Keychain took first (`add` never overwrites), where Android's get-or-create can
  race.
- **PIN attempts.** `getPinAttemptInfo()` is an `AsyncThrowingStream` that keeps the latest record
  only, as a `StateFlow` conflates, and yields only a record that differs from the one before. It
  reads the stored attempts on its first use where Android reads them when `UserPreferences` is
  made, so a `clearUserData()` before that first use is seen; after it, the stream keeps its
  record through a clear, as Android's does.
- **Key gate.** Android's `KeyGate` is a `@Volatile` flag and per-site `AtomicInteger`s; iOS keeps
  the flag, the keys and the counters behind one `OSAllocatedUnfairLock` (the Synchronization
  `Mutex` needs iOS 18), so a check and its count are one step. A refusal is a thrown
  `KeyGateClosedError`, never a trap, logged as Android logs it (`Key gate closed - <SITE>
  refused`, error level) under the `keys` category. The gate holds the keys between `load(_:)` and
  `close()`, as Android's does; `open()` with none loaded throws `KeyGateNoKeysError`, where
  Android's `check` throws `IllegalStateException`, and a failed open of the database closes the
  gate again.
- **PIN key.** Android generates the PIN key `nyx_kek_mac_key` in the Keystore (StrongBox where
  the device has one), an HMAC-SHA256 key whose bytes never reach the app. The Secure Enclave has
  no HMAC, so `SecureEnclavePinKey` makes a P-256 key in the Secure Enclave (Keychain item
  `nyx_pin_se_key`) and answers with `HMAC-SHA256(ECDH(sk, P(a)), "nyx-pin-se/v1")`, `P(a)` being
  a compressed point hashed from the Argon2 output. The key needs no user authentication, as on
  Android, since the PIN screen is what authenticates; it works only while the device is
  unlocked.
- **Vault file decoding.** The file is 121 bytes and nothing else: any other length, another
  magic, or a cost outside Navia's bounds is no vault (`VaultFormatError`), which an unlock reads
  as `unverifiable` and a `create` replaces while the vault is not committed. The header is read
  as bytes, never as text, so no Unicode form touches it.
- **Lockout clearing.** Android's `PinAttemptManager.clearExpiredLockout` ends a lockout that is
  still running and clears every count, and changes nothing once the lockout has run out, despite
  its name; the login screen calls it as the countdown reaches its last second
  (`remainingLockoutSeconds <= 1`). Clearing the total there restarts the ladder after every
  lockout, so while the screen is open Android never goes past the 1-minute lockout: about 7,200
  guesses a day. iOS ends a lockout only in that last second (under 2 s left), and only sets its
  end to 0: the total stays, so the next lockout is the next one of the ladder (5 minutes, 30
  minutes, 1 hour, then 24 hours), and only a right PIN clears it. A lockout with more time left
  is left running, whatever calls the clearing. The ported test that clears a lockout with a
  minute left clears one in its last second here, and checks the total is kept.
  The stored record keeps a total with no other count (`SecurePreferences`), so the ladder
  survives a relaunch; nyx-android's loader gets the same rule with its fix.
- **Biometrics.** Android reads `BiometricManager.canAuthenticate(BIOMETRIC_WEAK)`; iOS reads
  `LAContext.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics)` and maps its answer onto
  Android's codes (`BiometricsRepositoryImpl`): a lockout counts as available, as Android reports a
  locked-out sensor; no enrolled biometric, or no passcode on a device with a sensor, as none
  enrolled; no sensor as no hardware; a sensor the user refused to the app as hardware
  unavailable. iOS never reports Android's security-update-required and unsupported codes.
  Android's `launchBiometricEnrollment` opens `ACTION_BIOMETRIC_ENROLL`; iOS has no public way to
  open the Face ID or Touch ID enrollment, so it opens the app's page in the Settings app.
  `getBiometricStatusMessage()` returns Android's English lines, which nothing shows.
- **Jailbreak detection.** Android's `RootDetector` looks for root apps, `su` and `busybox`,
  writable system paths, Magisk, build properties, test keys and a working `su`. iOS has no build
  properties or test keys and an app cannot run a command, so `JailbreakDetector` looks for what
  a jailbreak leaves instead: the URL schemes of jailbreak package managers that an installed app
  handles (listed in `App/Info.plist`'s `LSApplicationQueriesSchemes`, without which
  `canOpenURL(_:)` answers false), jailbreak files and app bundles, a file written outside the
  sandbox, the files of rootless and semi-untethered jailbreaks, and an injected tweak library.
  `canOpenURL(_:)` runs on the main actor, so `isDeviceJailbroken()` is `async` where
  `isDeviceRooted()` is synchronous. The confidence ladder is Android's.
- **App integrity.** `AppIntegrityChecker` runs Android's checks over their iOS counterparts
  that a running app can answer: the bundle identifier for the package name, the App Store, TestFlight or a provisioning profile for the
  installer, `get-task-allow` for `FLAG_DEBUGGABLE`, loaded hooking libraries for Xposed and
  Substrate, the simulator for the emulator, and `P_TRACED` for the debugger. A debug build skips
  the same checks Android's does. It has no signing-team check and no
  file-name heuristic over the bundle (IA1, see Pre-launch security items): the first compared
  the app with a value that was a placeholder until a release set it, and the second matched
  ordinary files. The risk ladder tops out at medium, so no finding of this class blocks the app
  on its own.
- **Finding names.** The names of the jailbreak methods and the integrity checks (`Jailbreak
  Files`, `App Signature` and the others) are English, as Android's are, accepted literals
  outside the string catalog, like Android's.
- **Security check interval.** Both platforms skip a check within five minutes of the last one only
  when that one found nothing. Android measures the five minutes by the wall clock; `SecurityManager`
  on the monotonic clock, so setting the device's time back cannot hold the checks off. It runs one
  check at a time. iOS also checks again, forced, at the first unlock or return to the foreground
  after the lock refused the read of the accepted findings (a launch by a push on a locked phone),
  and after an erase, which the process outlives.
- **Integrity checks off the main thread.** Android's `DeviceIntegrityRepositoryImpl` runs the
  checks on its injected IO dispatcher. On iOS `checkDeviceIntegrity()` is a nonisolated `async`
  function, which runs on the global executor whatever actor calls it.
- **Security repository members.** Android's `SecurityRepository.checkDeviceIntegrity()` and
  `checkAppIntegrity()` answer true for an intact device and app; iOS names them
  `isDeviceIntegrityIntact()` and `isAppIntegrityIntact()` for the direction of the answer.
  `getPinAttemptInfo()` is an `AsyncThrowingStream`, so a failed read ends it with the error, and
  `getAppLockTimeoutMs()` and `DeviceIntegrityRepository.acknowledgeRisk()` throw, as the Keychain
  stores behind them do, where Android's `SharedPreferences` cannot fail.
- **Keychain access in tests.** The package tests run in the simulator's `xctest` tool, which has
  no Keychain entitlement, so every real Keychain call there fails with
  `errSecMissingEntitlement`. `KeychainStoreTests` check every query `KeychainStore` makes through
  a recording stand-in for the `SecItem` calls; `KeychainRoundTripTests` run the real Keychain
  only in a process that can use one and are skipped in the package tests.
- **Constants.** A time is a `Duration` named without its unit (`APP_LOCK_TIMEOUT_MS` is
  `AppConstants.Security.appLockTimeout`), the rest keep their Android values under lowerCamelCase
  names. Not ported, as only Android uses them: `Security.KEY_SIZE_BITS`, `CRYPTO_KEY_ALIAS`,
  `HMAC_KEY_ALIAS`, `HASH_ALGORITHM` and `HMAC_ALGORITHM` (Keystore and JCA names; iOS keys are
  CryptoKit and Secure Enclave keys, and `SecureEnclavePinKey` keeps the alias as its Keychain
  account name), and `Logging.MAX_BODY_LOG_SIZE`
  (OkHttp's `LoggingInterceptor`, whose iOS port logs no body). The constants of root detection and
  the integrity checks live in the classes that read them: `Security.RootDetectionConfidence`
  is `JailbreakDetector.confidence(detectedCount:)`, `RiskLevel` is `AppIntegrityChecker.RiskLevel`
  and `Misc.PACKAGE_NAME` is `expectedBundleIdentifier`; the signature constants have no counterpart
  (iOS has no signing-team check). Not
  ported, as nothing on Android reads them: `Security.PIN_MIN_VALUE`, `PIN_MAX_VALUE`,
  `MESSAGE_EDIT_WINDOW_MS`, `UI.DEBOUNCE_DELAY_MS`, `ANIMATION_DURATION_MS`,
  `SNACKBAR_DURATION_SHORT_MS`, `SNACKBAR_DURATION_LONG_MS`, `Logging.MAX_LOG_LENGTH`, and every
  constant of `Database`, `Cache` and `Misc` but `PACKAGE_NAME`. `AppConstants.kt` holds no
  message types and no WorkManager names: the DIDComm message types live in the classes that send
  and read them and are ported with those, and WorkManager's names and job ids
  (`TransferScheduler`) have no iOS counterpart. The socket's constants Android keeps in the
  classes that use them are in `AppConstants` too: `Network.pingInterval` (`NetworkModule`'s
  `pingInterval`), `WebSocket.baseReconnectDelay` and `maxReconnectDelay` (`WebSocketManager`),
  and `WebSocket.maxInboundFrameBytes`, which Android has no counterpart of.
- **Base64url.** `Base64Url` decodes strictly, as Android's does, and returns `Data`. Android's
  other base64url call sites (`WakePayload`, `Ed25519Verifier`, `DirectoryTrustAnchors`,
  `AutoDownloadCounts`) use the JDK's decoder, which also takes padding and non-canonical spellings;
  their ports keep that where it matters. `Base64Url.decodeLeniently` is that decoder, rule for
  rule, and `Ed25519Verifier` and `DirectoryTrustAnchors` decode with it.
- **Locks.** `AsyncLock` follows Kotlin's `Mutex`: fair, not reentrant, a waiter cancelled while
  it waits throws without the lock, one handed the lock as it is cancelled passes it on and throws,
  and a cancelled task that finds the lock free takes it. It has no owner token, so a reentrant
  request waits for itself as an ownerless `Mutex.lock()` does, rather than failing as
  `lock(owner)` would. `lock()` and `withLock` run on the caller's actor until they wait, so the
  calls an actor makes in turn queue in that order, as a coroutine's `lock()` queues before it
  suspends. `KeyedSerialExecutor` drops a key's lock when its last operation leaves, as
  `MediatorAuthAdvertiser`'s per-DID locks do; `MessageRepositoryImpl` keeps a conversation's queue
  for the life of the process, which orders sends the same way.
- **Clocks.** The monotonic clock is `ContinuousClock`, which counts through sleep as
  `elapsedRealtime` does; its instants mean nothing across a relaunch, where `elapsedRealtime`
  counts from boot, so a deadline that must outlive the process stores wall time as well.
- **Blob crypto.** The format is the same byte for byte, which `blob_fixture.json` pins on both
  platforms. Android runs it on `javax.crypto` (`AES/GCM/NoPadding`, HKDF over `HmacSHA256`); iOS
  on CryptoKit: `AES.GCM` with the same explicit nonce and the header as AAD, `HKDF<SHA256>` and
  `SHA256`. Each AEAD call covers one 64 KiB chunk on both, so a stream holds one chunk at a time
  and a chunk read reads that chunk's bytes only.
- **Blob streams.** Android's `BlobCipher` takes an `InputStream` and an `OutputStream`; iOS takes a
  `BlobByteSource` and a `BlobByteSink`, which read into and write from the cipher's own buffers,
  with conformers over `Data` (`DataByteSource`, `DataByteSink`) and over an open `FileHandle`
  (`FileByteSource`, `FileByteSink`, through `read(2)` and `write(2)`). `BlobRandomAccess.of(bytes)`
  and `of(channel)` are `DataRandomAccess` and `FileRandomAccess`, which reads with `pread` and so
  leaves the file's offset where it was, as a `FileChannel` positional read does. A
  `BlobRandomAccess` is `Sendable`, so a `BlobChunkReader` can serve several threads as Android's
  does.
- **Blob errors.** Kotlin's `require` throws an `IllegalArgumentException`, and `readChunk` an
  `IndexOutOfBoundsException`; iOS throws `BlobArgumentError` for both (a key or salt of the wrong
  size, sizes outside the format, a chunk index or offset outside the object, a negative blob length or an HKDF
  length out of range), so no value a caller passes crashes the app. That makes `BlobBuckets.pad`,
  `NyxBlob.chunkCount`, `ciphertextSize` and `chunkOffset` throwing functions. `EOFException` is
  `BlobEndOfDataError`, `BlobFormatException` is `BlobFormatError` with the same reason codes, and
  `ContentSizeMismatchException` is `ContentSizeMismatchError`. `encrypt`'s `paddedSize` is
  optional and nil means `BlobBuckets.pad(size)`, where Kotlin's default argument computes it.
  The size ladder is navia-wasm's `padded_size`: a floor of 64 KiB, four classes per octave,
  the cap of 100 MiB, 44 classes; the mediator grants only `72 + padded + 16 * chunks` of those. A
  length above the cap comes back unchanged for the callers' cap checks, as on Android. The fixture
  `blob_fixture.json` keeps its `padme` section for Android's sake; iOS no longer reads it.
  `BlobVerifier.update` takes the bytes as a buffer, so it has no range of an array to refuse.
- **Blob limits.** The largest padded size (100 MiB) and the chunk size (64 KiB) are
  `NyxBlob.maxPaddedSize` and `NyxBlob.chunkSize`, where Android keeps them (`NyxBlob`), not in
  `AppConstants`, which holds neither on Android.
- **Zeroing.** iOS zeroes the buffers Android `fill(0)`s, with `memset_s`, which the compiler may not
  drop: the plaintext buffers of encryption and of each opened chunk, the PRK and the derived
  `K_enc` bytes. From there on `K_enc` is a CryptoKit `SymmetricKey`, as it is a `SecretKeySpec` on
  Android, and that copy is the library's to clear on both. Neither platform reaches every copy:
  on iOS, the copies CryptoKit makes inside a call, the PRK inside the `HashedAuthenticationCode`
  CryptoKit returns, a `Data` that shared its storage and was copied on write, and bytes left in
  registers or on the stack. `readChunk` returns a copy of the content, which the caller wipes
  (`Data.wipe()`), as Android's caller zeroes its array.
- **Blob descriptions.** Android keeps the digest out of `EncryptedBlob.toString` and
  `BlobVerifier.toString`. Swift also writes a value's stored properties through its mirror (in
  `dump` and the debugger), so `EncryptedBlob`, `BlobVerifier` and `BlobChunkReader` carry mirrors
  and descriptions with their sizes only, and `BlobFormatError` describes itself by its code and
  chunk, as Android's message does.
- **Chat menu actions.** Android has one `ChatMenuAction`; iOS has the domain's nine and the
  modal's own `ChatMenuModalAction`, the four the modal hands back. The menu lists Search when the
  caller gives `onSearch` (the conversation's own menu does, the lists' long-press menus do not),
  then Mute or Unmute, named for what a tap does (the modal's entries pick `.mute` or `.unmute`
  from the conversation's muted flag), then
  Close whistle and Leave group when given, then Delete, and has no Chat entry: the menu opens from
  a conversation or its row, where a tap already opens it. Search calls `onSearch` and is never
  handed back, so `ChatMenuModalAction` has no case for it; the chat's view model takes the
  domain's `ChatMenuAction.search`, and the Chats and Whistles view models open the chat for it, as
  Android's do. `ChatMenuModalAction.chat` stays, as `ChatMenuAction.CHAT` does.
- **Results.** Android's `Result` is `AppResult` on iOS, so it does not shadow the standard
  library's `Result`; `getOrNull` is `value` and `getOrDefault` is `value(or:)`. `AppError` keeps
  the Android subclasses as cases with their default messages, `kind` names the case, and
  `ValidationError.messageResId` is `messageKey`, the string resource name.
- **Press feedback.** Android's ripple spreads from the touch point; iOS draws Material's pressed
  state layer in its place: the ripple's colour at 0.1 over the control, within its bounds, fading
  in over 75 ms and out over 150 ms as the ripple does. A plain `clickable` ripples in
  `LocalContentColor`. `MainActivity` draws the whole app in a `Surface` of the background colour,
  which sets it to `onBackground`, white, and every screen and dialog inherits that; so
  `nyxContentColor`, which carries it on iOS, is `onBackground` unless a view sets another. It
  also tints an icon button's icon and colours a text that names no colour. A long press on a chat
  row fires after Android's 400 ms with a haptic tap, as `combinedClickable` does.
- **Dialogs.** Android draws `BottomSheetModal`, `InfoModal`, `DeleteConfirmationModal` and
  `ChatMenuModal` in a Compose `Dialog`, a window of its own marked `FLAG_SECURE`
  (`SecureDialogWindow`), so screenshots and the app switcher show it blank. iOS draws each as a
  full-screen view that a screen places over its content: the scrim, the panel and the dismissal
  are the component's, and a window's own dim and its enter and exit animation are the presenting
  screen's; the privacy cover over the whole app stands in for the window's `FLAG_SECURE` (see
  Screen privacy). VoiceOver keeps to the panel, and its escape gesture is
  Android's back press. Android blurs the screen behind a modal with Haze when the caller passes
  a `HazeState`; the iOS modals draw no blur, and the screen that places one blurs its own
  content with `ModalBlur` (see Haze).
- **Icons.** Material icons map to SF Symbols (`MaterialIcon`), each drawn at the share of its box
  its Material path spans, so it stands the same size; the shapes differ in detail. A
  `CircularProgressIndicator` is the system `ProgressView`, white, 20 points.
- **Buttons.** A disabled `FlatButton` draws grey and still takes taps, on both platforms:
  `FlatButton.kt` never passes `enabled` to its Material `Button`. Compose's `CircleShape` and a
  50 dp corner on a short control are capsules. The login's PIN pad has the biometric key in the
  keypad's empty slot on both platforms, whenever biometrics are offered; the other PIN pads have
  none (see Login screen).
- **Avatars.** A generated avatar's initials follow `AvatarImage.kt` code unit for code unit:
  Kotlin's `trim` and `Char.isLetter`, and Android's `\s`, which
  ICU reads as Unicode's White_Space, so a no-break or an ideographic space separates words: a
  Japanese name typed with U+3000 between its two parts gets two initials. OpenJDK's `\s`, which
  a JVM unit test of `AvatarImage.kt` runs, is ASCII only and gives one; iOS follows the device.
  The colour is a gradient of the palette's sixteen pairs, picked from the id of the chat or the
  group, never the name: FNV-1a 32 over its UTF-8 bytes seeds a mulberry32 generator that gives the
  pair and the angle, the same on both platforms (`AvatarGradientTests`, `AvatarGradientTest`). A
  group member or a call participant takes the id of the direct chat with them, else the first DID
  the group knew them by; our own avatar takes `note-to-self`, the id every linked device names
  the note by. While a picture loads the tile shows its gradient without initials. Pictures
  load through `RemoteImageLoader`, which fetches `https://` URLs only and keeps no disk cache,
  for avatars as for logos; on Android only `OrgLogo` does both, and `AvatarImage` uses Coil's
  defaults. A whistle's row shows `OrgLogo` and its chat menu a generated avatar labelled as a
  group's, as on Android.
- **Highlighted text.** A search match is found as Android's `Pattern.quote` with
  `CASE_INSENSITIVE` finds it on ICU, which iOS runs too (`NSRegularExpression`): case folded
  across Unicode ("ан" finds "Ан", "ss" finds "ß"), accents significant, matches left to right
  without overlap, a blank query matching nothing (`HighlightMatcherTests`). OpenJDK, which a JVM
  unit test of `HighlightedText.kt` runs, folds A to Z only; iOS follows the device. With a blank
  query the text draws in the content colour, white, and the `color` passed in goes unused, on
  both platforms: a read chat row's name is white outside a search and white at 0.75 around the
  matches of one, though its preview is at 0.75 throughout. A text cut by its line limit ends in
  an ellipsis, as `ChatItem` asks for; `HighlightedText.kt` clips by default.
- **Search bar.** Neither platform debounces: each edit goes to the caller as it is typed. The
  keyboard's Search key lowers the keyboard.
- **Scrollable text.** On iOS 18 and later the thumb follows Android's geometry
  (`ScrollbarGeometry`) from the scroll view's geometry and phase, and fades in over 400 ms and
  out over 400 ms after 700 ms. iOS 17 does not report the scroll phase, so there the text shows
  the system scroll indicator. A viewport under 10 points makes Android throw (`coerceIn` on an
  empty range); iOS draws a thumb the viewport's height. iOS's rubber band takes the offset past
  either end, which keeps the thumb at that end. Android's `containerHeight` parameter is unused
  and has no counterpart.
- **Chat rows.** VoiceOver reads a row as one button, in the order it is drawn, and offers its long
  press as the action "More options" (`chat_more_options`), where TalkBack offers its generic long
  press. The time is `HH:mm` in the app's locale and the device's time zone. The caller resolves
  a group message's sender (Android's `groupPreviewSender`, which `ChatListPreviewTest` tests) and
  an attachment's preview text, and passes them in `ChatItemModel`.
- **Selection.** A selected `ContactItem` or `FilterButton` carries VoiceOver's selected trait;
  TalkBack says nothing of either on Android.
- **Banners.** A banner is at least 36 points tall, where Android fixes it at 36, so its text can
  grow with Dynamic Type. It announces its icon's label and its message when it appears and when
  the message changes, at low priority, which VoiceOver queues after what it is saying, as
  Android's polite live region.
- **Message bodies as text.** nyx-android builds a body with `org.json`, whose text escapes `/`
  (U+2028 and U+2029 it writes as they are, `org_json_fixture.json`); iOS hands Navia serde_json's
  compact text (`compactText`), which writes `/` as it is. Navia parses either text and packs the
  value with its members in name order, so the packed bytes are the same. The fixtures hold Android's text with `\/` written as `/`, which is both the iOS text
  and the value Android sends.
- **Parsing.** `JSONValue.parseStrict` is strict RFC 8259 and refuses more than 127 levels of
  nesting, as serde_json does in Navia; `org.json` (`JSONObject(parsing:)`) also takes comments,
  single quotes and unquoted names. Bodies come from Navia's serde_json text, so both read the same
  bodies, to the same org.json values: an integer that fits an `Int64` is an integer (`-0`
  included), anything else a double, an object member beyond a double fails the parse, and names
  are told apart by their code units.
- **Codec errors.** Where an Android codec throws `IllegalArgumentException` on our own input,
  the iOS codec throws a typed error (`FeaturesEncodeError`, `DescriptorBuildError`). A broken
  invariant that is a bug in the caller is a precondition, as Android's `require` there is: a
  `PeerFeatures` whose `attachments` is set when it does not list `attachments/1` or missing when
  it does, and a `CompactJsonSize` limit below 0 or of `Int.max`, which on iOS is 2^63 - 1 where
  Android's `Int.MAX_VALUE` is 2^31 - 1.
- **Text rules.** Android's `isBlank` and `take(n)` are ported as `AndroidText.isBlank` (Kotlin's
  whitespace set, so U+0085 is not blank) and `AndroidText.prefix(_:utf16Units:)`, which counts
  UTF-16 units as `take` does and drops a surrogate pair it would split, where `take` keeps half.
  Kotlin's `lowercase()` is `AndroidText.lowercase`, libcore's `CaseMapper`: a final Σ is ς, where
  Swift's `lowercased()` writes σ, judged by its neighbouring characters, and by Unicode's
  Final_Sigma rule past case-ignorable ones when the text holds U+0130 or a supplementary
  character, which libcore hands to ICU.
- **Secrets in descriptions.** `AttachmentDescriptor` and `AttachmentDescriptorItem` describe
  themselves without the blob id, key, digest, filename or caption, in `description` and in their
  mirror, so neither a log line nor a test failure prints them.
- **Markup sniffing.** Android reads the head as ISO 8859-1, upper-cases it with
  `uppercase(Locale.ROOT)` and matches its patterns with `Regex`; `MediaSniffer` matches the bytes,
  with `a` to `z` read as upper case. The answers are the same: the only other ISO 8859-1 letter
  whose upper case is ASCII is `ß`, whose `SS` no pattern can match. `\s` after `<svg` in an XML
  document is ICU's, as ART runs it: Unicode's White_Space, which in ISO 8859-1 adds NEL (0x85)
  and the no-break space (0xA0) to the ASCII spaces. OpenJDK's `\s`, which a JVM unit test of
  `MediaSniffer.kt` runs, is ASCII only; iOS follows the device.
- **Media files.** Android reads an MP4 and moves its moov through a `RandomAccessFile`, and an
  image through an `InputStream`; iOS reads and writes through `MediaFile` (`pread`, `pwrite`,
  `ftruncate`) and reads an image from a `BlobByteSource`, buffered by 16 KiB as Android's
  `BufferedInputStream` is. `EOFException` is `MediaEndOfFileError`, which the guard names
  `truncated` as Android does. `moveMoovFirst` opens the file for reading and writing and creates
  a missing one empty, as `RandomAccessFile(file, "rw")` does. Its `chunkBytes` must be positive, a
  precondition, where Android loops for ever on 0 and throws `NegativeArraySizeException` below.
- **Media test inputs.** Android's tests write their MP4s through Media3's muxers and their ZIPs
  through `java.util.zip`, which iOS has neither of. `TestRecordings` writes the layouts the tests
  take from Media3 1.11.1's `Mp4Writer` itself (chunks of over a second of each track, AVCC access
  units, `co64` chunk offsets, zero times and the 400 000-byte streamable moov reserve), and
  `MediaSnifferTests` lays out an archive as `ZipOutputStream` writes it (UTF-8 names, data
  descriptors after deflated entries, the central directory) with stored deflate blocks and a zero
  time, where Java deflates and writes the clock. `TestPng`'s IDAT is stored deflate data too. The
  recordings' timestamp jitter comes from SplitMix64, not Kotlin's `Random(seed = 7)`, so their
  timestamps differ from Android's within the same 2 ms. The sniffer reads no deflated data and the
  guard and `Mp4MoovFirst` read no samples, so each case tests what Android's does; the shared
  fixture's heads are `TestZip`'s and come out byte for byte.
- **Image decoder.** Android decodes a picked photo with `ImageDecoder`, or with `BitmapFactory`
  and `ExifInterface` on API 26 and 27, and its tests run each case on both. iOS has one decoder,
  ImageIO: `ImageReencoder` reads the header with `CGImageSourceCopyPropertiesAtIndex` (the size,
  the EXIF orientation, `HasAlpha`) before any pixel memory exists, and decodes with
  `CGImageSourceCreateThumbnailAtIndex` from the full image, oriented, at about the size it is
  scaled to, then draws it to the exact box in an 8-bit sRGB bitmap, which converts the colours
  and, for the whistle geometry, scales up. The rules hold as Android's: the orientation applied,
  the long edge at most 2 560 (whistle: exactly 2 048, the short edge centre-cropped to a multiple
  of 64), the 100 MP, 64 MiB and 10 MiB caps, the formats taken (JPEG, PNG, GIF, WebP, HEIF, AVIF)
  and the order of the refusals. Where they differ: ImageIO answers no size for a header past its
  own limits (a JPEG of more than 100 MP, a PNG whose data is far too short for its size), so the
  pixel cap then reads the size the bytes name (`storedSize`: JPEG, PNG, GIF and WebP), and an HEIF
  or AVIF past ImageIO's limits is refused as `undecodable` where Android says `tooManyPixels`. An
  HEIF or AVIF of more than one image is `animated` only when ImageIO reads it as a sequence (its
  type `public.heics` or `public.avis`, or the sequence's own properties in the source's); of a
  collection that is no sequence, such as a spatial photo's stereo pair, the header and the decode
  are the primary image's (`CGImageSourceGetPrimaryImageIndex`), as Android's decoder takes the
  primary image. Any other format with more than one frame stays `animated`, as `isAnimated` says
  on Android. An animated GIF, WebP or PNG of at most 10 MiB is not re-encoded: `AnimatedImageSanitizer`
  rewrites its bytes and it goes as an `image` of type `image/gif`, `image/webp` or `image/apng`,
  played by ImageIO (`CGAnimateImageDataWithBlock`, from memory) where Android plays it through
  Coil's animated decoder. PNG or JPEG follows the header's `HasAlpha` (an RGBA or `tRNS` PNG, a GIF with a
  transparent index, a WebP or AVIF with alpha), where Android asks the decoded `Bitmap`. The
  decode is standard dynamic range, so no gain map reaches the output, as on Android. Of
  `ImageReencoderDeviceTest`, the HEIC case writes its EXIF Make, Model and GPS position in the
  test, where Android reads a fixture macOS ImageIO wrote; the gain-map case writes an Ultra HDR
  JPEG on Android, whose gain map is ISO 21496-1's, but the simulator's ImageIO writes no ISO gain
  map (`kCGImageDestinationEncodeToISOGainmap` fails there), so iOS's writes Apple's own, as an
  iPhone's camera does, into a JPEG (a second image the MPF segment points to) and into an HEIC
  (an auxiliary image). No test here covers an ISO gain map, nor an HEIC's `tmap` item. A failed
  `malloc` of the source buffer or of the output is a refusal, as Android's caught
  `OutOfMemoryError` is, but an allocation inside ImageIO or Core Graphics that fails may end the
  process first.
- **Image encoder.** Android writes with `Bitmap.compress` (Skia's libjpeg-turbo at quality 82, its
  PNG encoder); iOS with ImageIO's `CGImageDestination` through a `CGDataConsumer`, JPEG at a
  `kCGImageDestinationLossyCompressionQuality` of 0.82 (`BitmapEncoder.platform`). ImageIO's
  quality curve and tables are Apple's, so neither the bytes nor the sizes of an output match
  Android's: what holds is the format rule (PNG with alpha, a baseline JPEG otherwise), the size and
  crop, the 10 MiB cap and the guard check. The thumbnail keeps Android's limits and steps (128 px,
  2 048 bytes, qualities 75, 60, 45, 30 and 20), with ImageIO's sizes: a smooth 128 x 96 picture
  fits at 75 with about 150 bytes to spare, and pure noise fits at none, so a detailed picture may
  take a different step, or fit at none, where Android's encoder gives it one. `CapturedPhotos` writes its upright frame at ImageIO's 0.95.
- **Encoder metadata.** `Bitmap.compress` adds one block to a JPEG, the APP2 ICC profile, which
  Android's `IccProfileDroppingStream` leaves out. ImageIO adds more and has no option to leave them
  out (setting their dictionaries to null writes a broken file or adds an `iTXt` chunk): an APP1
  Exif block (the colour space and pixel size) to every JPEG, an APP13 Photoshop block whenever a
  quality is given, an APP2 ICC profile outside sRGB, and an `eXIf` chunk to every PNG.
  `EncoderMetadataDroppingSink` drops these four by their identifiers before the picture data and
  passes everything else on, so the output carries no metadata block, as Android's carries none
  (JFIF, tables, frame and scan; `IHDR`, `sRGB`, `IDAT`, `IEND`), and anything else an encoder
  writes still reaches the guard. An encoder that regressed into an empty Exif APP1, as `ThumbnailerTest` fakes, is thus
  cleaned on iOS rather than refused; `ThumbnailerTests` fakes an XMP APP1 for the guard case and
  tests the Exif one apart.
- **Image memory.** Android reads the source into a `ByteArray` it `fill(0)`s and collects the output
  in a `CappedBuffer`; iOS reads it into a `ZeroingBuffer`, zeroed with `memset_s` when it grows,
  once decoded and when released, which ImageIO reads in place (a `Data` without a copy), and
  collects the output in a `CappedImageOutput` zeroed the same way, handed over as `SecretBytes`.
  ImageIO writes a whole picture in one call, which `EncoderMetadataDroppingSink` holds and zeroes
  once passed on. Out of reach on both platforms: the decoder's and the encoder's own working
  memory (ImageIO's output buffer before it reaches the consumer), and the pixels of the decoded
  and drawn bitmaps, which `CGImage`, like a recycled `Bitmap`, does not zero. The tests can read
  what `zero()` and `detach()` leave, not the memory freed.
- **Camera frames.** Android's `CapturedPhotos.upright` takes the frame as a `ByteArray` it zeroes;
  iOS's takes and returns `SecretBytes` and wipes the frame, since an `inout Data` cannot promise an
  in-place wipe. It decodes without the EXIF orientation, as `BitmapFactory` does, sampled by the
  same power of two as `inSampleSize`, through `CGImageSourceCreateThumbnailAtIndex`, which rounds
  the short side where libjpeg rounds each side up: a sampled side may differ by one pixel. The
  domain port `CapturedPhotoRepository.keep(jpeg: inout Data, rotationDegrees:)` is unchanged here.
- **Image test inputs.** `TestImages` writes its JPEGs and PNGs with ImageIO, and `TestBitmap` stands
  for an `ARGB_8888` `Bitmap`. A WebP source is lossless (`TestWebp`, a simple-code `VP8L` writer),
  where Android's is lossy: ImageIO has no WebP encoder. `noise` draws `java.util.Random`'s values
  (`JavaRandom`), so its pixels are Android's; `gif` is Android's byte for byte. `cameraJpeg` leaves
  out the Exif APP1 and the APP13 ImageIO writes before it adds the camera's blocks, so the source
  carries one Exif block, as a camera's does. The ICC case encodes a Display P3 source, since
  ImageIO writes no profile for sRGB. `ExifInterface`'s reads are ImageIO's properties, and its
  `hasThumbnail` is a second SOI in the bytes, since ImageIO makes a thumbnail of a small picture
  whether one is embedded or not.
- **Voice note file.** Android's `VoiceMp4Writer` drives Media3's `Mp4Muxer` with one metadata
  entry, `Mp4TimestampData(0, 0)`. iOS has no muxer that leaves the clock out: `AVAudioRecorder`
  and `AVAssetWriter` stamp mvhd, tkhd and mdhd with the time they write, which the iOS case of
  `should show why the timestamp entry is there` shows with `AVAssetWriter`. So `VoiceMp4Writer`
  writes the boxes itself: `ftyp` (`isom`, minor 0x20000, `isom`, `iso2`, `mp41`), `mdat`, then
  `moov` with version 0 mvhd, tkhd and mdhd at time zero, `hdlr` "SoundHandle", an `mp4a` entry
  with its `esds`, one chunk a second and `stco` offsets. The bytes differ from Media3's where it
  writes `co64` offsets; what the guard and a player read is the same.
- **Voice encoder.** Android feeds `MediaCodec` each read and takes each frame's time from the
  codec; iOS converts the 16-bit PCM with `AVAudioConverter` to AAC-LC at 32 kbit/s, mono, gives
  each frame the time of its first sample (the first read's time plus 1 024 samples a frame), and
  reads the AudioSpecificConfig out of the converter's magic cookie, an ES_Descriptor. The
  converter primes the stream with 2 112 samples, which come out as frames too.
  `MediaCodecVoiceEncoderTest` drives a fake codec; `AudioConverterVoiceEncoderTests` runs the
  platform's encoder, so it counts and times real frames and checks the configuration bytes.
- **Microphone.** Android opens `AudioRecord` at 16 kHz. iOS records through `AVAudioEngine`'s
  input node at the hardware's rate (48 kHz on an iPhone) and converts to 16 kHz mono 16-bit with
  `AVAudioConverter`, so every recording is 16 kHz; half a second is held, the newest samples
  dropped beyond it, as an `AudioRecord` overrun drops them. An interruption (a call) or a change
  of the engine's configuration ends the recording as a failed read. The grant is
  `MicrophoneAccess` (`AVAudioApplication`), which asks only from `request()`, never as anything
  is made. The input node has a format to record from only while the audio session takes input,
  so the session goes to the record category and active (`prepare()`) before the format is read;
  an input that is not handed back, or that is released without starting, lets go of the session
  again, and a buffer that comes in another format than the one read then gets a converter of its
  own. The session's category, mode and options are saved before it is taken and put back
  whenever it is let go of (a stop, a failed start, a session that does not go active), so later
  playback is not silenced by `.record`; Android's `AudioRecord` takes no session.
  `AudioRecordVoiceSourceTest`'s shadowed record is `FakeVoiceInput` here, and one case adds a
  48 kHz float input; the session's cases are iOS's only (the format read once prepared, an input
  with none, a prepare that throws, a release without a start, a buffer in another format, and
  the setting put back, on `FakeAudioSession`). The engine's own path (the tap, the start, the
  interruption and configuration-change stops) runs on no test and is on the device checklist
  (plan R14).
- **Recording loop and the lock.** Android records on its IO dispatcher and the lock starts
  `discard()` undispatched; iOS records on a `Thread` of its own, and `discardForLock()` tells the
  microphone to stop before it returns and hands back a task for the lock's suspending part.
  `VoiceRecordingRepositoryImpl` keeps its calls in order with a chain of tasks in place of a
  `Mutex` and an undispatched `discard()`; a caller cancelled while it waits for its turn gets
  `CancellationError` once the turn comes, without running, where `Mutex.withLock` throws at once.
  The lock's wiring of `discardForLock()`, `VoiceDrafts.discardAll()`, `CameraVideos.onLocked()`
  and `CapturedFrames.onLocked()` belongs with the transfer layer's lock cleanup.
- **Video transcode.** Android runs Media3 Transformer; iOS reads with `AVAssetReader` and writes
  with `AVAssetWriter`: H.264 High at the same bitrate and the same size rule, AAC-LC at
  128 kbit/s, mono or stereo, at 44.1 or 48 kHz. A video composition turns the frames upright and
  scales them, so the output's track carries no turn; it renders BT.709, which brings HDR down to
  SDR, at the input's nominal frame rate, at least 1 and at most 60 fps, a constant rate where
  Transformer keeps the input's frame times; a slideshow under 0.5 fps would otherwise round to a
  frame duration AVFoundation raises on. `AVAssetWriter` writes no metadata item when `metadata` is empty, but it
  stamps mvhd, tkhd and mdhd with the clock and writes the moov after the samples with no reserve,
  so `finish` zeroes the times and frees any `udta`, `meta` or `uuid` (`Mp4TimeScrubber`), moves
  the moov first, and runs `ContainerMetadataGuard` on the result, which Android leaves to its
  provider; the output is `ftyp`, `moov`, `mdat`, with no `free` box. The probe reads
  `AVURLAsset` (the natural size, a preferred transform of whole quarter turns, the length rounded
  to the millisecond) where Android reads `MediaMetadataRetriever`'s keys; a mirrored or slanted
  transform fails it. Sources are `file://` paths; no-such-file and no-permission errors are
  SOURCE_GONE. A stop, a failed append, or a writer seen failed at a poll ends every pump at once
  on its own queue (`SamplePumps`), as the inputs of a failed writer never call a pump again; the
  reader and the writer are cancelled in one place once the pumps are done, and the transcode
  waits for that before it deletes the output. A cancellation of the caller while the source is
  opened or the output is read back is thrown as `CancellationError` and the output deleted, as
  Android's coroutine cancellation is, never a FAILED outcome.
- **Video transcode tests.** Android cannot encode on the JVM, so it drives Media3's muxer by hand
  and stops a Transformer that waits for a codec; the simulator has AVFoundation's encoders, so
  `AVFoundationVideoTranscoderTests` runs real transcodes of videos `TestMedia` writes through
  `AVAssetWriter`. Android's only: the metadata provider cases (`should leave exactly one entry
  for the muxer, Mp4TimestampData(0, 0), whatever the input carried`, `should add
  Mp4TimestampData(0, 0) to an input that carried nothing`), the thread checks of the two stop
  cases, and `Media3LogsTest`. The probe's missing keys (no width, zero height, no length) run on
  `probe(width:height:rotationDegrees:durationMs:)`, as `AVAssetWriter` cannot write such a file;
  the retriever's refused source is a file AVFoundation does not open. iOS's own: the frame rate
  cases and `SamplePumpsTests`, which runs the pumps over a fake reader output and writer input,
  one never ready again.
- **Camera captures and the file store.** `CapturedFrames` turns each frame with
  `CapturedPhotos.upright` (see Camera frames), handing it the frame as `SecretBytes` and keeping
  the `SecretBytes` it returns, so the kept frame is the one copy; its tests run on that turn.
  `VoiceRecorder`, `VoiceDrafts` and `CameraVideos` take
  `MediaFileStore`, what they use of `AttachmentFileStore`; their tests run on `TestMediaFiles`,
  which keeps Android's rules for `tmp/`, holds and the sweep. A camera recording's URI is
  `file://` and the path as it is, as Android's `"file://" + absolutePath`.
- **Filename corpus.** `FilenameSanitizerTest`'s random corpus uses Kotlin's `Random(seed)`, which
  Swift has no port of; `FilenameSanitizerTests` runs the same properties over a SplitMix64 corpus.
- **Domain types.** Names are Kotlin's in lowerCamelCase. An enum keeps the Kotlin constant name as
  its raw value (`MessageStatus.sending` is `"SENDING"`), which is what nyx-android stores; a
  spelling of its own stays a separate member (`WhistleCloseReason.wireValue`,
  `ChatFilter.displayNameKey`). A sealed class is an enum with associated values. `Long` is
  `Int64`, `Int` is `Int`; times and durations in models and repositories stay `Int64`
  milliseconds under their Kotlin names (`getAppLockTimeoutMs()`), where `FeaturesLimits.sendInterval`
  is a `Duration` as the constants are. `ByteArray` is `[UInt8]`, but the camera frame
  `CapturedPhotoRepository.keep(jpeg:rotationDegrees:)` zeroes is `inout Data`. `Bitmap` is
  `CGImage`, Media3's `Player` is `AVPlayer` (and `AttachmentPlaybackRepository` is `@MainActor`),
  `org.json`'s `JSONObject` is the port's `JSONObject`, of `JSONValue`s, and Navia's
  `DidCommMessage` is `UnpackedMessage`, so the domain does not import the bindings. A Kotlin
  default argument is a protocol extension overload, and a `toString` that keeps ids, DIDs, names
  or URIs out of logs is the same `description` and `debugDescription`.
- **Suspending calls.** A `suspend fun` is `async`. It `throws`, unless it returns a `Result`,
  whose error is its failure (the domain's `Result` is `AppResult`, `kotlin.Result` is
  `Result<_, any Error>`), or Android documents that it never throws
  (`SecurityRepository.upgradeLegacyPinRecord`, `PushRegistrationRepository.removeRegistration`);
  Navia's `isInitialized` and `close` do not throw either. Every repository and port is
  `Sendable`, but `AttachmentPlaybackRepository`, which is `@MainActor`.
- **Streams.** A `Flow` is an `AsyncStream`, or an `AsyncThrowingStream` where it reads a store
  that can fail, and each member says whether it is hot or cold. A Room query is cold: each stream
  reads when it is iterated and yields again on every change. A `SharedFlow` signal is hot with no
  replay (`AsyncStream<Void>`, a new stream on each access). A `StateFlow` is a property for its
  value and an `observe…()` stream that starts with it (`NetworkConnectivityRepository`).
- **Clock reads.** A model member that reads `System.currentTimeMillis` takes the time instead:
  `Message.isEditable(now:)`, which is a property on Android; `Message.createTextMessage`
  takes a `NyxClock`. Each defaults to the wall clock. A new message's id is
  a lowercase UUID, as Android's `UUID.toString()` writes it.
- **Text rules.** `MessageId`, `MessageText` and `MessageSearchResult.getMatchSnippet` count
  UTF-16 units, as Android's `String.length` does, and whitespace is Kotlin's `Char.isWhitespace`
  (`KotlinRules`): the no-break spaces are whitespace, U+0085 is not, where Swift's own rule says
  the opposite. A Swift string holds no unpaired surrogate: one read from UTF-16 is U+FFFD, which
  `wireBytes` counts as the three bytes Android counts for the surrogate.
- **Search snippets.** Where Android's `substring` or `take` would throw, `getMatchSnippet` cuts
  each part at the message's ends and leaves a crossed part empty: a query longer than
  `maxLength`, lowercasing that changes the message's length (`İ` lowercases to two units), and a
  `maxLength` under 3 for a message with no match. `MessageModelTests` pins each one.
- **Initials.** `User.initials` takes the first character of a word as a whole grapheme, so an
  emoji, or a letter with a combining mark, stays whole where Kotlin takes its first UTF-16 unit;
  each scalar is uppercased by Java's single-character rule (`ß` stays, `ᾳ` becomes `ᾼ`).
- **Peer features.** `PeerFeatures.features` is an array in the order the names were listed, each
  once, as Kotlin's `LinkedHashSet` keeps it; two values compare and hash as sets. Kotlin's
  `require` in `init` is a throwing initializer (`PeerFeatures.Invalid.attachmentsMismatch`), and a
  value fixed in code has `init(attachments:otherFeatures:)`, which always holds.
  `PeerAttachmentSupport.accepts` is false under a negative `max_bytes`, where Kotlin's range is
  empty.
- **Notification ports.** `NotificationAccess.fullScreenIntentBlocked` is Android's full-screen
  intent permission (API 34+), which iOS does not have. `WakeNotifier.canShowMessageWakes` asks
  whether notifications are allowed and their alerts are on, where Android asks whether the
  messages channel is not set to off; iOS has no notification channels. It is `async`, where
  Android's is not, because `UNUserNotificationCenter` hands out its settings through a callback
  only.
- **Attachment images.** `AttachmentImageLoading` is the port of Coil's `NyxAttachmentFetcher`, its
  memory cache and its decoder: a request names an `AttachmentImageRef` and gets a `CGImage`, or an
  `AttachmentViewError` with Android's `AttachmentViewException.Reason` and the decoder's
  `decodeFailure` (see Image decoder isolation).
- **JSON.** nyx-android reads and writes every mediator frame with Android's own org.json, which
  is lenient (unquoted words, single quotes, comments, `=` and `;` separators, `null`, `true` and
  `false` in any case, octal after `0` and hexadecimal after `0x`), writes `/` as `\/`, writes
  numbers in the JDK's form (`1e5` as `100000`, `1e20` as `1.0E20`, `-0.0` as `-0`), keeps the
  first place of a repeated name with the last value, reads `[1,,2]` with an absent element, and
  takes a NaN or an infinity in an array but cannot write it back. `JSONSerialization` and
  `Codable` do none of this, so iOS ports org.json, rule for rule, and the transport code and the
  body codecs use the port, as nyx-android uses its one org.json for both. A body adds two forms of
  the same values, for the text that crosses the Navia FFI only, which serde_json writes on both
  sides: `compactText`, serde_json's compact writer, and `JSONValue.parseStrict`. It reads text as UTF-16 code units, as Java does, and tells names and strings apart by
  them, as `String.equals` does: Swift's `String` equality takes canonically equivalent text for
  the same (`é` and `e` with a combining acute, the Kelvin sign and `K`), where an Android object
  keeps two members. Its objects and arrays are values, where Android's are references, so a
  change to an object taken out of another does not reach it; and `put` has no overload for a
  Swift array, so the Kotlin trap of a list written as the string `"[did:…]"` cannot be written.
- **Double digits.** Android writes a double with JDK 17's `FloatingDecimal` (the JDK
  nyx-android's CI runs Robolectric on), which for some doubles writes other digits than the
  shortest that read back: `9.2437E20` is `9.243699999999999E20`, `1e23` is
  `9.999999999999999E22` and the least double is `4.9E-324`. iOS writes the shortest digits, in
  the JDK's layout (`9.2437E20`, `1.0E23`, `5.0E-324`). The text reads back as the same double on
  both; the digits differ for 38 of the fixture's 1,294 doubles. org.json writes a number in this
  form only where it rewrites JSON text: a frame's `json` member, a handler document's parsed
  body, a control frame's members. Integers up to the `Long` range are written alike, and no frame
  the mediator relays or the app sends carries a number of the other kind.
- **Lone surrogates.** Java strings can hold an unpaired surrogate; Swift strings cannot. An escape
  that decodes to one (`"\ud800"`) reads as U+FFFD on iOS, where Android keeps the surrogate, and
  okio's `utf8Size` counts a lone surrogate as one byte where it has no Swift counterpart. A text
  frame never holds one on either platform: both sockets decode UTF-8 with replacement. Android's
  `withoutNul("\uD83D\u0000\uDE42")`, which joins the pair into `🙂`, has no Swift input.
- **Nesting.** The JSON reader recurses once per level on both platforms. A thread's stack holds a
  few hundred levels on iOS (about 450 in a debug build on a 512 KiB stack) and thousands on
  Android, so the port refuses text nested deeper than 256 (`JSONTokener.maxNestingDepth`), which
  Android reads; `MediatorEnvelope` then keys such a frame on its text, as a frame org.json cannot
  read. The mediator and Navia read every JSON value with serde_json, which refuses more than 128
  levels, so no genuine frame comes near it.
- **Ids.** Android mints ids with `UUID.randomUUID().toString()`, lower case; `UUID().uuidString`
  is upper case, so iOS mints them with `WireLimits.newID()`, which lowercases it.
- **Mediator DID.** Android reads the mediator's DID from `BuildConfig.FIXED_MEDIATOR_DID`; the
  plaintext builders, the control client and the AUTH take it as a parameter, which the app fills
  from `MediatorEndpoint`.
- **Texts that leave secrets out.** Android hides the session nonce and a reply's body from
  `toString()`. iOS hides them from the description, the debug description and the mirror
  (`dump`) of `MediatorSession`, `MediatorConnection` and `ControlResult`, and `Nack` writes the
  number of ids, not the ids. `MediatorSession` lists its features in declaration order, where
  Android lists them in the order the session named them.
- **Refused frames.** `FrameTooLargeException` is a `RuntimeException`; `FrameTooLargeError` is an
  error of its own, not an `AppError`, with the same message, and a logged one writes
  `FrameTooLargeError: Frame of 786,433 bytes is over the 786,432-byte budget`. `FrameBudget.check`
  logs the refusal as Android's `checkFrameBudget` does.
- **Use cases.** A use case's `operator fun invoke` is `callAsFunction`, and `UseCase.kt`'s four
  interfaces are protocols with primary associated types. A use case is a struct; the four inbound
  handlers and the classes that hold state (`NaviaInitializer`, `DeferredReceipts`,
  `ResendMessageUseCase`'s send lock, the ledgers of `RetryFailedMessagesUseCase` and
  `RetryPendingGroupFramesUseCase`) are final classes,
  and a coroutine `Mutex` is NyxFoundation's `AsyncLock`. A `kotlin.Result` return is
  `Result<_, any Error>`, and a `CancellationException` that Android rethrows past a catch-all is
  a `CancellationError` rethrown the same way. A type that logs takes a `NyxLog` through an
  internal initializer, which the tests give a recording sink in place of Robolectric's log
  shadow.
- **Use case streams.** A repository member that returns a `Flow` returns a stream, which fails
  when it is read, so a repository call that throws on Android (Mockito's `thenThrow` on the
  `Flow`-returning member) is a stream that fails on its first read on iOS
  (`GetRecentContactsUseCaseTests`, `SearchPeopleUseCaseTests`). `SearchMessagesUseCase` emits one list and ends; a Swift stream
  cannot see an error its reader throws, so where Android pins exception transparency the port
  pins the single emission. `NaviaInitializer.observeNaviaState()` is conflated as a `StateFlow`
  is: a reader sees the current state, then the latest.
- **Text in use cases.** Ids, DIDs and search text compare by UTF-16 code units, as Kotlin's `==`,
  `contains` and hash maps do (`isSameText`, `containsText` in `UseCase/KotlinSemantics.swift`,
  `CodeUnitKey`), where Swift's `String` equality takes canonically equivalent text for the same;
  `trim()` is Kotlin's (`kotlinTrimmed`), and a sort is
  stable, as `sortedWith` is. Each rule `KotlinText` holds (equality, `trim()`, `length`,
  `isBlank()`, the one-unit case mappings) lives there once, and the `String` spellings call it.
- **Use case logs.** The log lines are Android's, written through `NyxLog`, without Android's
  emoji, and an error is named by its Swift type: a failed Navia initialise logs `Failed to
  initialize Navia: TestFailure` in the tests, where Android's logs `RuntimeException`.
- **Navia lifecycle.** The Navia framework links at build time, so `NaviaInitializer` has no
  `UnsatisfiedLinkError` branch, and its two tests are not ported. `NaviaRepository.close()` does
  not throw, so `cleanupOnLogout()` does not either, and the test of a close that throws is not
  ported; Android's test of a cancelled close is `a cancelled cleanup still closes Navia and resets
  to Uninitialized`.
- **Authentication state.** `AuthenticationStateManager` takes as closures what Android takes as
  `Provider`s, called at the first logout, lock or PIN that needs them; its `Mutex` is an
  `AsyncLock`, and its state flows are values with `observeIs…()` streams. The PIN, setup and
  logout entry points and the jobs they launch run on the main actor, as Android's run on
  `Dispatchers.Main`. `onLogout()` throws `CancellationError` when its caller is cancelled while
  another move of the session holds the session lock, and logs nothing out then (`should log
  nothing out when the logout's caller is cancelled while the close holds the lock`).
  `EngagedCallHook` is not ported: the app has no calls, so the close always follows the lock at
  once.
- **App lock cleanups.** Android's `AppLockCleanup.onLocked()` suspends, and the lock starts each
  one undispatched, so its part before the first suspension runs before the close. Swift has no
  undispatched start before iOS 26, so iOS splits it: `onLocked()`, synchronous on the main actor,
  runs for each cleanup in turn before the close, and `finishAfterLock()` (nothing by default)
  runs as a child task of the lock's teardown, which a PIN or a logout cancels. A cleanup whose
  `onLocked()` throws is logged by its type, and its `finishAfterLock()` does not run. The parts
  a cleanup stops are factories that may throw, where Android's are built by Dagger, so
  `TransferLockCleanup` runs each step of its `onLocked()` past one that throws and never throws
  itself, and `finishAfterLock()` still empties `tmp/`, as Android's `finally` does. Its wait for
  the recorder's discard is not cancellable (`Task.value`), so it checks the cancellation once the
  discard ends, and `TransferManager.cleanUpAfterLock()` checks it before and after it empties
  `tmp/`: a PIN or a logout that cancels the teardown leaves `tmp/` and the next sweep alone, as
  Android's `emptyTmp()` throws on a cancelled coroutine. The players, the image cache and the
  export directory it stops are S10.5's `AttachmentPlayers`, `AttachmentMemoryCache` and
  `ExportDirectory`, through the ports `AttachmentPlayersCleanup`, `AttachmentImageCacheCleanup`
  and `ExportDirectoryCleanup` that S10.2b declared beside it, which they conform to; each of the
  three is a synchronous call within `onLocked()`, as Android's three are before its first
  suspension.
- **Logout order.** Android cancels a PIN's pending Navia initialise and permission request as the
  session ends. iOS also cancels them as the logout starts, before the attachment transfers stop:
  that stop runs on a task of its own and lets the main actor go, and an initialise queued just
  before would start in that window and open Navia again (`should not open Navia after logout when
  the login's initialise had not started yet` pins it). Nothing before the session end lets
  Android's main thread go.
- **Inbound wait.** Android bounds the wait for the inbound handlers with `withTimeoutOrNull` under
  `NonCancellable`. iOS races the wait and the bound, each on a task of its own, so a cancelled
  caller does not cut it short either; at the bound the wait is cancelled and the close does not
  wait for it to end, so a handler that ignores cancellation does not hold Navia open (`should
  close Navia at the bound without waiting for a handler that ignores cancellation`). The bound
  runs on the manager's clock, a `TestClock` in the tests.
- **App lock policy.** Kotlin's `now - backgroundedAt` wraps when the span does not fit in a
  `Long`, and Swift's subtraction would stop the process, so `AppLockPolicy` takes a span it cannot
  hold as a reason to lock, failing closed (`should lock, not trap, when the time in the background
  does not fit in 64 bits`). `defaultTimeoutMs` is public, as the default of the timeout argument.
- **Session use cases.** Where an Android use case's catch-all takes `Exception` without
  rethrowing `CancellationException`, iOS's takes every error, a cancellation included, and
  answers its error result (`EnableBiometricsUseCase`, `ValidatePinUseCase`,
  `SaveUserProfileUseCase`, `GetAvailableLanguagesUseCase`, `SetLanguageUseCase`); where Android
  rethrows it, iOS rethrows `CancellationError` (`SetupPinUseCase`, `CompleteOnboardingUseCase`,
  `GetStartDestinationUseCase`, `UpdateDisplayNameUseCase`, `DisconnectWebSocketUseCase`). The PIN
  check is Kotlin's `isDigit` over six UTF-16 units, shared by `SetupPinUseCase` and
  `ChangePinUseCase`, and the display name limits count UTF-16 units before the trim, as Kotlin's
  `length` does. `GetUserProfileUseCase` and `RequestNotificationPermissionUseCase` let a
  repository failure through, as Android's do.
- **Navia threading.** Android runs every Navia call and `destroy()` on the injected IO dispatcher. `NaviaManager` is an actor on a serial dispatch queue of its own (its
  executor), where what blocks runs: building an instance (its tokio runtime and that runtime's
  threads), preparing the store's
  directory, and releasing an instance. The bindings' async calls run on Swift's global executor,
  where they convert their arguments and wait, without blocking a thread, for a future Navia's
  own runtime drives. The actor is free at those waits, so a long unpack holds up neither a store
  read nor a close; initialisation is serialized by an `AsyncLock`, Android's `initMutex`. The
  tests pin that nothing reaches Navia on the main thread and that the blocking work runs on the
  manager's queue.
- **Navia release.** Android destroys an instance with `destroy()`; a call that reaches it once the
  destroy has begun gets UniFFI's `IllegalStateException`, which the manager reports as
  `NaviaClosedException`. The Swift bindings have no `destroy()`: an instance is released with
  its last reference. A call holds the instance it read, so a call in flight when `close()` runs
  finishes normally, and the instance is released on the manager's queue once the call returns;
  `close()` itself returns at once. A release cannot fail, so the two tests of a failing destroy
  have no port.
- **Navia cancellation.** Navia's calls do not stop for a cancelled caller on either platform.
  Kotlin's `withContext` throws `CancellationException` on its way in and out; `NaviaManager`
  checks for cancellation before and after each operation, and an open whose caller was cancelled
  meanwhile leaves Navia closed, as on Android. `close()` cannot be cancelled on iOS: it runs in
  a task of its own, which waits for an initialise under way, since `NaviaRepository.close()` does
  not throw and the app lock has to close Navia; Android's close is cancellable while it waits
  for the mutex. `NaviaRepositoryImpl`'s members do not throw, so where Android rethrows a
  `CancellationException` iOS answers the operation's error, `Failed to …: null`, the one error
  of the repository that carries a cause: the `CancellationError`.
- **Navia errors and logs.** Kotlin's `DidCommException` subclasses are the cases of the
  bindings' `DidCommError`, with the same messages; the manager's and the repository's texts are
  Android's. A failure is logged by its `DidCommError` case or its Swift type, never by its
  message, which can quote a DID, a key or a path: a failed open logs `Failed to initialize Navia:
  DatabaseError`, where Android's `Logger.e` is handed the exception. `not found` is matched in
  any case as Kotlin's `contains(…, ignoreCase = true)` matches it, by UTF-16 code units.
- **Navia seed.** Android wipes the `ByteArray` it handed to `open`, which UniFFI copies into a
  native buffer. iOS hands `open` a `Data` over the `SecretBytes` buffer itself
  (`withUnsafeData`) and wipes the buffer however `open` ends. The bindings copy the bytes into a
  `[UInt8]` and a `RustBuffer` of their own, out of reach of the wipe; Navia zeroes its copy once
  it has derived the store key, but not when it refuses the seed's length.
- **Navia store.** Android keeps `navia.db` in `filesDir`. iOS keeps it in
  `Library/Application Support/navia` of the app's own container, never the app group's, which
  the notification service extension reads. The directory is excluded from backups and has the
  protection `completeUntilFirstUserAuthentication`, what Android's credential-encrypted
  `filesDir` gives, and not plan §1's `completeUnlessOpen`: Askar's SQLite pool closes a
  connection idle for 10 minutes, or open for 30, and opens another, and opens more when calls
  overlap, so under `completeUnlessOpen` those opens would fail in the background time after a
  device lock, and Navia exposes no pool options that would open every connection with the store
  and keep it open. The store's entries stay encrypted by Askar under the key from the Navia
  seed. The manager sets the protection and the exclusion again at each open, and the
  protection on each of `navia.db`, `-wal` and `-shm` that exists. The simulator keeps no
  protection class, so `NaviaStorageTests` pins the protection asked of a recording
  `FileManager`; reading the store after a device lock, past the pool's 10 minutes, is on the
  device checklist (plan R14).
- **Navia batch read.** Android's `getBatch` answers a `Map<String, String>`, a `LinkedHashMap`;
  iOS answers its entries, `[(key: String, value: String)]`, in that map's order: a key Navia
  returns twice keeps its first place and its last value, keys being the same when their code
  units are.
- **Mediator DID read.** Android's `UserPreferences.getString` cannot fail. The DID is behind the
  data keys on iOS, so `getOwnMediatorDid` is `async throws` and throws while they are not
  open; a caller that would generate a DID on nil does not generate then. NyxNavia does not see
  NyxPersistence: the composition root hands the repository the `AccountStore` read.
- **Work that outlives the caller.** `SendAttachmentsUseCase` writes the rows and hands the message
  over in an unstructured `Task` it awaits, which the caller's cancellation does not reach, where
  Android runs them under `withContext(NonCancellable)`. Its message id is a lowercase UUID, as
  Kotlin's `UUID.randomUUID().toString()` is, and its timestamp comes from an injected `NyxClock`
  (`SystemClock()` by default), where Android reads `System.currentTimeMillis()`.
  `IncomingAttachmentMessageHandler` reads `receivedAt` from a `NyxClock` too, where Android takes a
  `() -> Long`.
- **Attachment use case shapes.** `KeepCapturedPhotoUseCase` takes `inout CapturedPhotoParams`, as
  Android's `ByteArray` is one the repository zeroes in place, and the description of the
  parameters leaves the bytes out. `OpenAttachmentPlayerUseCase` and `CloseAttachmentPlayerUseCase`
  run on the main actor and hand out an `AVPlayer`, where Android's hand out a media3 `Player` on
  the main thread. The observe use cases answer an `AsyncStream` or `AsyncThrowingStream` where
  Android's answer a `Flow`. `AttachmentTransferRepository.onDescriptorStored(messageId:)` does not
  throw: Android's documents it as one that only enqueues, reading, writing and sending nothing,
  and iOS's signature says so.
- **Notification permission after a transfer.** `DownloadAttachmentUseCase` and
  `SendAttachmentsUseCase` share one helper for the first-transfer request, which logs a failure by
  its type and rethrows only `CancellationError`, as Android's catch of `Exception` rethrows
  `CancellationException`.
- **Group leave.** `GroupRepository.leaveGroup` answers an `AppResult` on iOS, where Android's
  answers a `kotlin.Result`, so `DeleteConversationUseCase` reports a failed leave by the
  `AppError`'s type (`errorTypeName(_:)`, the refusal's name for a `GroupFailure`), as Android's
  names the throwable's class.
- **Invite and group results.** Where Android's use case fails a blank or over-long input with an
  `IllegalArgumentException`, iOS's answers an `AppError.validationError` with the same message:
  in an `AppResult` (`CreateGroupUseCase`, `SendGroupInviteUseCase`,
  `AcceptGroupInviteUseCase`, `RejectGroupInviteUseCase`, `LeaveGroupUseCase`,
  `RemoveGroupMemberUseCase`) or as a `Result`'s failure (`SendAuthMessageUseCase`,
  `SendInviteMessageUseCase`). The two send use cases throw a send that fails with
  `CancellationError`, where Android's mock throws `CancellationException`, so a send that throws
  in Android's tests is one that fails in the port. An `AppResult` that is still `.loading`, which
  no repository answers, counts as a failure: `UnknownError` (the
  error type its `Result.error` carries) in `GenerateInviteQrCodeWithRetryUseCase`, "Result is
  still loading" elsewhere (`AppResult.failure`
  in `UseCase/KotlinSemantics.swift`). `AppResult<String>` has no null success, so
  `GenerateInviteQrCodeWithRetryUseCaseTest`'s `successful but null link returns Error without
  rendering` is not ported, and the use case has no null-link branch.
- **Group repository.** Android's `GroupRepositoryImpl` members are suspend functions that answer a
  `kotlin.Result` and rethrow a `CancellationException`; iOS's answer the protocol's `AppResult` and
  do not throw. A caller cancelled before or during the call gets a failure whose `AppError.cause`
  is the `CancellationError`, with nothing logged, and so does one whose pack or send throws a
  `CancellationError` (`should rethrow cancellation raised while packing the roster and keep the
  member queued`). `leaveGroup` and `removeMember` run in an unstructured `Task` the caller's
  cancellation does not reach, Android's `withContext(NonCancellable)`, and `rosterLock` is an
  `AsyncLock`, Kotlin's `Mutex`. `getLeftMemberNames` keys by Swift's `String`, the type the
  protocol names, so two group ids or DIDs that only canonical equivalence makes the same share an
  entry, where Kotlin's map keeps them apart; every other comparison is by code units. The log
  lines are Android's, with the DIDs, ids, nonces and names left out and an error named by its
  `AppError` kind or its Swift type. The bounds of the removals kept while the creator is unknown
  are `AppConstants.Group.maxPendingRemovalsPerMember` and `maxPendingRemovalsFromNonMembers`.
- **A roster's checks.** Android's `updateGroupMembers` reads our own member row and the sender's
  before it takes `rosterLock`, and applies the roster with the row it read. Our leave, or the
  creator's removal of us, can commit in between: the roster then writes its members back into the
  group, as current members, and rewrites the CLOSED conversation's participants without our old
  group DID, so our old messages read as somebody else's and a later rejoin cannot file them under
  our new DID. iOS reads both rows in the transaction that writes the roster, as the accept, the
  leave and the removal read theirs, and such a roster writes nothing and fails as a roster for a
  group we are not in, or from a sender who is not a member, does. Two cases of
  `GroupRepositoryImplMembersTests` pin it and have no Android counterpart: `should write nothing
  for a roster whose group we left before the roster's transaction` and `should write nothing for
  a roster whose sender left before the roster's transaction`. Android's gap is known and not fixed
  yet.
- **Group DID of a failed create or accept.** Android's `createGroup` and `acceptIncomingInvite`
  mint our group DID and advertise it as class `chat` before they store anything, and leave it
  registered with the mediator, and unknown on the device, when they end before the group is
  stored. `createGroup`: the AUTH fails or is cancelled, the profile read is cancelled, or the
  member or the conversation insert throws or is cancelled. `acceptIncomingInvite`: the join ends
  before its transaction commits, because the AUTH fails, the socket is not connected or refuses
  the accept, the check repeated inside the transaction refuses the invite, or the transaction
  throws or is cancelled. iOS withdraws it on each of those exits as a leave withdraws its DID,
  with `MediatorAuthAdvertiser.advertiseLater`: the closing advertise, in a task of its own, on a
  connection that lists `push/1` (on any other, as for a leave, a change sends nothing and the
  mediator's 30-day purge covers the DID). A group DID advertises as `chat` only while our member
  row and the group's conversation are both stored, so a `createGroup` whose conversation insert
  fails after its member insert still sends the closing advertise. It never withdraws the DID of a
  group that was created or a join that committed. The DID's Navia keys stay, as Android keeps
  those of every DID it minted and never stored; only the keys of an ended membership are
  deleted, by `deleteKeysOfEndedMemberships`. `GroupRepositoryImplUnstoredDidTests` pins each
  exit, and `should refuse the accept in its transaction when a roster claims the inviter's DID
  while ours is advertised` (GroupRepositoryImplTwoGroupsTests) the refusal inside the
  transaction. Android follow-up: withdraw it there too.
- **Group writes and cancellation.** Android's `GroupRepository` writes answer a `kotlin.Result`
  and its mocks can throw from them; iOS's answer an `AppResult` and do not throw, so
  `IncomingGroupMessageHandler` and `RetryPendingGroupFramesUseCase` check for cancellation after
  each one (`Task.checkCancellation()`; the sweep gives the charged attempt back first). The
  handler's cancellation tests cancel the task while the stubbed write waits, and its `should
  report an ordinary failure as unhandled` fails `validateInviteAccept`, the one repository read
  on the way that throws. Android's `RetryPendingGroupFramesUseCaseTest` scripts a fake of its
  own; the port scripts the shared `FakeGroupRepository` and reads the replays off its calls. A
  second sweep is refused through a flag, Android's `Mutex.tryLock`.
- **Invite and group seams.** The clock reads (an invite's TTL, an incoming group invite's
  `receivedAt`, the cutoff of the ended memberships' keys) go through `NyxClock`, and the waits of
  `GenerateInviteQrCodeWithRetryUseCase` and `ResumeUnconfirmedInviteAcceptsUseCase` through an
  injected sleep, which the tests point at `VirtualTime` (NyxTestSupport), their `runTest`
  scheduler: a test waits for `sleeperCount` and moves the time by hand, where Android's
  `advanceTimeBy` and `runCurrent()` do. `IncomingInvitationHandler` posts an INVITE's prompt
  through an injected launcher, an unstructured `Task` in the app and a queue the tests run, where
  Android launches on the WebSocket scope.
- **Invite and group logs.** The lines are Android's. An error Android names by its class is named
  by its `AppError` kind or its Swift type (`Roster broadcast failed: DatabaseError`,
  `Could not resume unconfirmed invite accepts: TestFailure`), and the QR code's attempt line names
  no contact (`Attempt 1 of 3 to generate the QR code`), where Android's names it. A DID or a
  nonce in a debug line is cut by `LogRedaction` (`UseCase/LogRedaction.swift`), which the chat,
  receipt, invite and group handlers share.
- **iOS-only invite and group tests.** The port adds tests of the cancellation branches Android
  does not pin: `should rethrow a cancellation while storing the contact`
  (ProcessInviteAcceptUseCaseTests), `should rethrow a cancellation of the accept instead of
  reporting it` and `should carry the message of an accept that throws`
  (AcceptInvitationUseCaseTests), `should rethrow a cancellation during the wait between attempts`
  and `should rethrow a link request the repository answers as cancelled, without a retry`
  (GenerateInviteQrCodeWithRetryUseCaseTests), `should rethrow a cancellation of the profile read`
  (AcceptGroupInviteUseCaseTests), and SendAuthMessageUseCaseTests, of a use case Android does not
  test.
- **Test timing.** Android's use case tests drive a virtual clock (`runCurrent()`,
  `advanceUntilIdle()`); iOS's run on real threads and wait for the call a step is waiting for,
  with a deadline (`waitUntil`, `TestGate` in NyxTestSupport). Mockito's mocks are hand-written
  fakes there, whose stubs answer by argument as `whenever` lines pile up (`StubTable`, `Replies`).
  Mockito's `inOrder` across mocks is a `Timeline` the stubs write to, and `waitUntil` runs its
  condition on the caller's actor, so a main-actor suite reads main-actor state in it.
- **Where the document readers live.** Android keeps `InboundBodySize` in `domain/model`; it
  reads a `JSONObject`, so iOS keeps it in NyxProtocol beside `InboundMessageJson`, and a domain
  module that reads a handler document depends on NyxProtocol. NyxDomain has no copy.
- **Signature library.** Android verifies a directory signature with Tink's pure-Java
  `Ed25519Verify`; iOS with CryptoKit's `Curve25519.Signing`. Both verify the fixture's two
  signatures and both refuse an S that is not below the group order (`Ed25519VerifierTests`), so
  a signature cannot be rewritten into a second one that verifies. A mock of the verifier on
  Android is a type that conforms to `Ed25519Verifying` on iOS, which `SignedDirectoryVerifier`
  takes.
- **Directory errors.** Android throws `DirectoryRejectedException`, `JsonCanonicalizationException`
  and `IllegalArgumentException` with a message; iOS throws `DirectoryRejectedError`,
  `JsonCanonicalizationError` and `MediatorOriginError`, one case per message, whose `description`
  is the message. Where Android's tests check the exception class (and once a message's text),
  the ports check the case. None carries a value from the document or the URL.
- **Directory text.** The verifier reads the body as Android does, UTF-8 into the org.json port.
  A lone surrogate escape (`"\ud800"`) is U+FFFD on iOS, which the canonical bytes write as its
  UTF-8 where Android's `toByteArray` writes `?`, so the two would verify different bytes; the
  signer writes serde_json text, which holds no lone surrogate. Android decodes ill-formed UTF-8 in
  native code (`StringFactory.newStringFromUtf8Bytes`) and Swift with `String(decoding:as:)`, both
  with U+FFFD; whether they replace a malformed run with the same number of U+FFFD is not checked,
  and a document holding one is not one the signer writes.
- **Directory freshness.** A document carries a signed `expires_at`, at most 45 days after
  `generated_at`, and counts as expired once the device's clock is more than 24 hours past it.
  Neither verifier reads a clock: the caller passes `freshAt` (epoch millis, no default), the
  data source the clock's now and the cache nil, so a cached document loads after its expiry, as
  threads that are already open read the organisation's DID from it. An expired list or entry is
  `directoryExpired`, is not cached and does not raise the version floor; `refresh(force:)` never
  answers with an expired cached document, inside the throttle window and under a 304 included,
  while `observeDirectory()` keeps giving it. Android's `DirectoryClock` is NyxFoundation's
  `NyxClock` here. Both timestamps are parsed by one rule, the shape first and then the real
  calendar in UTC (`parseDirectoryTimestamp`, which checks the bytes where Android uses a regex
  and the mediator another), with the vectors of `DirectoryTimestampTests` shared by the three.
- **Mediator URL.** `MediatorOrigin` reads the WebSocket URL with `JavaURI`, a port of the parser
  of Android's libcore `java.net.URI`, which takes an underscore in a host name
  (`wss://my_mediator.example.org`) where the JDK's leaves the host null; the JVM unit tests of
  nyx-android run the JDK's, the app runs libcore's, and iOS follows the app. The
  `NumberFormatException` libcore lets through for an IPv6 literal with an IPv4 part beyond an
  `int` is `MediatorOriginError.notAValidURI`, as the caller sees any other refused URI.
- **Trust anchors.** `DirectoryTrustAnchors.knownKeyIds()` is an array in the order the anchors are
  listed, where Android's is a `Set`. The key id is matched code unit for code unit, as Kotlin's
  map lookup matches it. A release build trusts `nyx-dir-prod-2026a`, which signs, and the standby
  `nyx-dir-prod-2026b`; a debug build also trusts `nyx-dir-dev-2026`, as Android's `BuildConfig.DEBUG`
  build does, and holds it as `fixtureAnchors`, the key the shared fixture is signed with, which only
  `SignedDirectoryVerifier.fixture` trusts, for the UI tests' seeded directory.
- **Directory cache files.** Android keeps the cache in `filesDir/directory`, credential-encrypted
  storage its `allowBackup="false"` keeps out of backups. iOS keeps it in `directory` under
  Application Support, with the file protection `completeUntilFirstUserAuthentication` on the
  folder and each file written in it, and the folder excluded from backups. Android renames with
  `File.renameTo`; iOS with POSIX `rename`, which replaces the target as Android's filesystems do,
  and both clear the target and try once more when the rename fails. A load or a write that fails
  logs the error's type name only.
- **Directory fetch.** Android tightens OkHttp's connect, read and write timeouts to 15 s on a
  client built from the app's (`newBuilder()`); iOS runs on the app's pinned session and sets the
  request's `timeoutInterval` to 15 s, the longest wait for data at any point of the request,
  connect and read included (a `URLSession` has no write timeout of its own). A failure logs the
  `URLError` code, never the URL. A cancelled caller gets `directoryUnavailable` with the
  `CancellationError` as its cause and no log line, where Android rethrows the
  `CancellationException`.
- **Directory version floor.** Android reads the highest verified version with
  `UserPreferences.getLong`, which cannot fail. `SecurePreferences` reads the Keychain, which can
  refuse before the first unlock: a floor that cannot be read is never taken as zero, and the
  refresh or the entry fetch it guards answers `directoryUnavailable` and logs a warning. The
  Keychain can refuse a write while a read still answers from memory, so the repository keeps the
  highest version it has verified in memory too, as Android's `SharedPreferences` holds its saved
  map, and each fetch is held to the higher of that and the preference. A floor the preference
  will not take is logged, still guards every later fetch in the process, and is written again on
  the next raise; the document that verified is still the answer. Both repository calls answer a caller cancelled while it waits for the lock or the
  network with `directoryUnavailable` and the `CancellationError` as its cause. The throttle reads
  the injected `NyxClock`, where Android reads `System.currentTimeMillis()`.
- **Whistle results.** Android's `openWhistle` and `closeWhistle` rethrow a
  `CancellationException`; iOS answers a cancelled caller with `messageError` and the
  `CancellationError` as its cause, and no log line, so Android's `should rethrow cancellation
  while creating the whistle conversation` is `should hand the caller its cancellation while
  creating the whistle conversation, as the cause of the open's error` here. As on Android, a
  cancellation at the conversation write or at the send leaves the pending record (and, at the
  send, the conversation) to the seven-day sweep. On Android a cancellation while the open waits
  for the index lock leaves a stored record that no index lists, which the sweep never reaches;
  iOS removes the record on that exit (and on any other failure to index it) before rethrowing,
  so the sweep's index covers every record, and the order of store then index is Android's
  (`a cancelled open that waits for the index lock leaves no pending record behind`). Android
  follow-up: remove the record there too. The two inbound handlers
  throw only `CancellationError`, as Android's rethrow only `CancellationException`.
- **Whistle DID after a failed open.** Android leaves the whistle DID advertised when an open fails
  after its advertise. iOS asks the advertise writer for that DID's closing advertise
  (`MediatorAdvertising.advertiseLater(_:)`) on each of those exits: no nonce, a pending record
  that could not be stored or indexed, a conversation that could not be written, an open that
  could not be packed or sent. So the mediator keeps no route for a DID nothing receives on.
- **Whistle handshake transactions.** iOS only. Android's accept and close write the rebind, the
  status and the notes with separate DAO calls. Here each step's writes commit in one
  `DatabaseTransactionRunner` transaction, with the status gate read inside it, and what is not
  the database's (the Navia secure store, the socket, the advertise, the directory fetch, the
  queue's flush) happens after the commit or before it, never inside:
  - an open stores the conversation and the first message together, before the open leaves, so a
    process death cannot leave a thread with no first message;
  - an accept commits the rebind, the status, the auto reply and the attachments record together,
    reads the status inside, and a source close that landed after the pending record was read
    stays closed, and the thread is told (`an accept does not overwrite a source close that lands
    after the pending record is read`); a failure in any of them leaves the whistle pending for the
    redelivery (`an accept whose attachments record fails leaves the whistle pending and stores
    nothing`, `an accept whose auto reply cannot be stored leaves the whistle pending`);
  - the queue is flushed after that commit, and a flush that fails does not undo the accept (`a
    queue that cannot be flushed does not undo the accept`); the pending record is deleted last;
  - a close moves the status by compare-and-set from the status it validated and stores its note in
    the same transaction (`a close that cannot store its note leaves the whistle active`, `a close
    from the opener DID does not overwrite a status that moved since it was read`); the
    directory, which a close from the opener DID of an active whistle asks, is read before it.
  `MessageRepositoryImpl` flushes and resends under the in-flight holder count, so the flush and
  the outbox do not send one row twice (`flushRacesOutbox`).
- **Whistle thread rebind.** The source applies the organisation's move of a thread to a new DID
  as Android does, in one transaction: the sessions and the peer of the old DID go, an outbound
  session to the new DID starts from `rk` with the hello and resend owed, then, through the
  `alongside` closure of `RatchetService.rebindPeer`, the thread is read again, the organisation's
  messages (`sender_id` and `wire_sender_id`) and the quotes that name the old DID move to the new
  one, and the participant is written last. The new session is announced (`SessionReady`) only
  after the commit, so a failure anywhere rolls the pair back to the old DID and a redelivery
  starts over, and what the flush serves finds the thread on the new DID. iOS differences:
  - the type is `DIDCommType.whistleThreadRebind`, not a `RatchetWire` constant, because every
    whistle type lives in `DIDCommType`; `threadRebindIsNeverBare` holds it out of the bare sets;
  - the directory-DID check reads the cached directory only (`orgDirectoryRepository.observeDirectory()`,
    its first value) and never asks the mediator: no request leaves on a whistle path, so when no
    directory is cached the check passes (`rebindWithoutACachedDirectory`);
  - the `alongside` closure is passed down the same chain as Android's (`RatchetPacking`,
    `RatchetSealer`, `NaviaManager.rebindRatchetPeer`, `NaviaRepository.rebindRatchetPeer`), and
    the thread is read again inside the transaction, so a close that lands during the move keeps
    the thread closed on the old DID (`rebindReadsTheThreadInsideTheTransaction`); a failed
    participant write rolls the pair, the messages and the quotes back with it
    (`rebindReplayAfterAFailureCompletes`, `rebindFailureKeepsTheOldPair`,
    `rebindFailureKeepsTheQuotes`), and the hello and the resend run only once the thread names
    the new DID (`rebindServesAfterTheThreadMoved`);
  - a stored quote that names the old DID is rewritten to the new one in the same transaction
    (`MessageStore.getQuotingRowsOf`, `rebindMovesQuotes`); whistle threads keep quotes on iOS, so
    without it a quote of the organisation's messages would stop finding its original;
  - a cancellation inside the ratchet step's result is rethrown as a cancellation
    (`rebindCancellationInTheResult`, `rebindCancelledTask`), and a refusal logs a fixed line with no
    DID (`rebindRefusalLogsNoDid`, `rebindLogsNoDid`);
  - iOS has no whistle link yet, so the owed hello leaves with the next outbox flush (the
    `SessionReady` nudge). For T16: route `busy` beside `thread-rebind`, wake the whistle link after
    the rebind, and run the rebind cases again over the onion link.
  - the thread's queued rows resolve their recipient from the participant at send time
    (`flushAfterARebind`); whistles have no control-outbox or timer rows (`partyOf` is nil for a
    whistle), reactions, edits and deletes are refused for whistles both ways, and `delivered`
    receipts are sent once and not queued, so there is nothing addressed to the old DID to move.
- **Whistle thread DID.** Android's `PeerDid` is a regular expression. iOS scans the UTF-8 bytes
  (`PeerDID.isWellFormed`): `$` matches before a trailing newline, and Swift's `Regex` matches by
  grapheme, so a DID with a newline or a combining mark could pass either way. The cases are
  Android's, and `did:peer:2.Ez6LSabc\n` is added.
- **Whistle first message.** Android's `WhistleRepositoryImpl.openWhistle` and iOS's store the
  first message `sending` under an id of its own, and it leaves for the thread DID after the
  accept. A whistle that is pending queues every message the same way; `getFailedMessages` and
  `failStaleSendingMessages` leave those rows alone, and a resend into a pending whistle returns
  the row as stored.
- **Whistle character counters.** Android removed the running counters of the start form and the
  thread composer (`whistles_start_counter`, `whistles_thread_counter`). iOS removed the strings,
  the counter views and `StartWhistleTexts.counter` with them; the too-long reason shows once the
  draft passes the limit. The thread composer's reason is announced politely as it appears
  (`PoliteAnnouncement`), where Android marks it a live region. Android's "report composer footer
  height 0" is an Android layout detail with no iOS counterpart: the composer's height is its
  safe-area inset's.
- **Whistle seams.** Android reads `System.currentTimeMillis()` for every time it stores and
  `BuildConfig.FIXED_MEDIATOR_DID` for the whistle DID's routing key; iOS takes a `NyxClock` and
  the mediator DID, and the server's own DID from `MediatorDidRepository`. The nonce's 32 bytes come from NyxSecurity's `SecureRandom`
  (`SecRandomCopyBytes`), Android's `SecureRandom`.
- **Push transport.** Android receives a wake as an FCM data message, with no `notification`
  block, and its own code posts what it shows. iOS receives it as an APNs alert with
  `mutable-content: 1`, whose text is the neutral "New message" in the system's language (the
  `loc-key`), and the notification service extension rewrites the alert before it shows: the
  texts of the kinds `p` carries, or the neutral text, in the app's language. A chat, a whistle
  and a wake it cannot read all show the neutral "New message" (IA6, nyx-android 81e0209), so the
  lock screen never says the phone holds a whistle; only a connection has a text of its own. Apple sees no kind,
  as Google sees none. A push without the version `"1"` is delivered as it was sent, where
  Android ignores it, because the extension cannot drop an alert. Android's
  `onDeletedMessages` (FCM dropped wakes) has no APNs counterpart, and a new token reaches the
  app delegate, which calls `PushWakeHandler.onNewToken`, where the FCM service receives it.
- **One alert for every kind.** Android posts one notification per kind, with a fixed id each.
  The extension cannot pick a notification id, and every wake alert carries the collapse id `m`,
  so each replaces the one before (plan O3). The extension reads back the wake alert still
  delivered by the `nyx.kinds` key it puts in every alert it delivers, and shows its kinds
  together with the new wake's, in Android's order, joined by " · " ("New message · New
  connection", a text two kinds share showing once); a wake that cannot be read adds "New message" to them, as Android's separate
  neutral notification would stand beside the others. It records what it shows in the push state
  (`kindsShown`), and the app takes a kind out of the set when the user opens the list that shows
  it, so the next alert drops it. A kind shown by a wake that wrote nothing (while off, when the
  state could not be written, or at the end of the time budget) is marked with `nyx.unrecorded`
  and stays; a kind the state holds that the alert on screen does not show never comes back. The
  extension starts afresh when no wake alert of its own is still delivered (the user opened or
  swiped it away). An update of a showing kind alerts again every time, where Android alerts
  again at most once per 30 minutes: the extension keeps no alert times yet.
- **Rings without the notification permission.** Android asks for `ring` only while it can post
  the ring notification, and takes every wake off otherwise. CallKit shows a ring without that
  permission, so iOS registers `apns-voip` at every level with push. While no message wake can
  show there is no `apns` registration, and the rings are registered alone under a device push key
  of their own, only after `push-unregister "apns"` was ACKed, which takes `apns-voip` off with
  it. Such a phone gets no cancel wake (the mediator sends it to a registration with `message`,
  and iOS would not show it), so a call the caller cancelled rings to its deadline on it. The
  mediator is told nothing new, but a mailbox registered for `apns-voip` alone lets it infer that
  notifications are not allowed there.
- **"New message" beside a push's ring.** Android decides before it posts. The extension cannot
  drop an alert, so the app takes a wake alert that shows only "New message" off the screen while
  a VoIP push rings (`RingNotices`): one from up to 8 s before the ring at once, a later one
  within a quarter of a second, whose sound may still be heard. A new alert replaces the one
  before and takes its own date, so the extension marks the kinds that waited longer
  (`nyx.older`), and those stay. The notice comes back without a sound when the ring ends with
  neither an opened app nor a "Missed call"; if the process ends during the ring, it does not.
- **Wakes while off.** Android posts nothing for a wake that arrives while background delivery is
  off, or while a logout's clean-up is owed. An APNs alert always shows (plan R8: no filtering
  entitlement), so iOS shows the neutral "New message" beside the kinds the replaced alert
  showed, and writes nothing, as Android writes nothing.
- **Device push keys.** Android imports each key into the Keystore for decryption only, and the
  Keystore opens a wake without handing the key out. The iOS Keychain has no such key, so each
  key is a generic password (service `com.nyx.nyxchat.push`, account Android's alias), in the
  shared access group the app and the extension list, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`,
  never synchronized, and CryptoKit opens the wake in the process (plan R6). The two slots are
  Android's A and B, the current one recorded in the push state, so the plan's
  `push-key.current` and `push-key.pending` are the current slot and the other one, and rotating
  is one write of the push state, with no Keychain rename. The access group comes from the
  Info.plist key `NyxSharedKeychainAccessGroup`, since iOS gives a process no API to read its
  team prefix. `deleteAll` tries both slots and throws the first failure after, where Android
  stops at the first. The package tests run in a process with no Keychain entitlement, so the
  Keychain itself answers `errSecMissingEntitlement` there and the queries are pinned through a
  recording fake; reading a key in the extension while the device is locked is on the device
  checklist (plan R14).
- **Push state.** Android seals its file under a Keystore key, because the file holds the FCM
  token, and keeps it in `noBackupFilesDir`. iOS keeps it unsealed in the app group container,
  `Library/Application Support/push/state`, since the push core holds no key but the device push
  keys: written with `completeUntilFirstUserAuthentication` protection, so the extension reads it
  while the device is locked, as it reads the keys, and with the `push` directory excluded from
  backups, so a restored or transferred install starts at the defaults. The APNs token in it is
  therefore protected by the file protection only. Two processes share the file, so nothing is
  cached (Android serves reads from memory) and an update holds an exclusive `flock` on
  `push/state.lock` for its read and write, waiting at most 2 seconds for the other process. A
  file that does not decode reads as `unreadable` and is replaced by the next write, as on
  Android; a file that cannot be read at all reads as `unreadable` too, but an update then throws
  and leaves it, since it may be readable again later. iOS has no Firebase, so Android's
  `firebaseContacted` (`firebase_contacted`) is `apnsContacted` (`apns_contacted`): set before
  every call that can register the install with APNs, cleared once it is unregistered. No
  install predates the state, so there is no step-3
  `background_delivery_off` marker to take over. `registerRequests` is an `Int32` that wraps as
  Kotlin's `Int` does.
- **APNs token.** Android fetches an FCM token from Firebase; iOS registers for remote
  notifications (`UIApplication.registerForRemoteNotifications`) and waits for the device token the
  app delegate hands on (`APNsTokenClient.didRegisterForRemoteNotifications(deviceToken:)`), as
  lowercase hex, which the registrar sends with `platform` `apns`. A token that arrives with no
  fetch waiting goes to `PushWakeHandler.onNewToken`, the iOS side of FCM's `onNewToken`. Deleting
  the token is `unregisterForRemoteNotifications`, and there is no Firebase Installation to delete,
  so every clean-up Android makes as `deleteToken` and `deleteInstallation` is one call. Whether the
  install may hold a token is `apnsContacted`, Android's `firebaseContacted`, recorded before the
  call as Android's `contacting` does, so a fetch cancelled while the system's registration is
  still pending is cleaned up too; iOS also counts a token on record and what the system says
  (`isRegisteredForRemoteNotifications`). APNs hands an install the same token
  again more often than not, so the install's token reset at the first registration and the
  replacement after a `forbidden` or `invalid` registration unregister and register again but may
  not change the token, where FCM always hands out a new one. A replacement that hands back the
  refused token sends no second frame: the registration stays owed, and until the next logout a
  refusal of that token is not answered with another replacement, so each later connection sends
  one `push-register` and leaves the install registered with APNs. A token registered under
  another account then stays refused until APNs rotates it or that account's registration goes:
  its `push-unregister "*"` ACKed, or the mediator's purge after 30 days. Open, for
  nyx-android's push protocol and the mediator to decide: how a token the app cannot rotate leaves
  an account that logged out without its unregister ACKed, so the next account on the install can
  register it. Until then that account gets no background delivery, and a wake the mediator still
  sends for the old account opens under neither device push key and shows "New message". iOS
  gives no error for unregistering, so the logout's owed deletion (`pendingLogoutCleanUp`) is kept
  for the port's sake.
- **Token wait.** The system can leave a registration for remote notifications unanswered for as
  long as APNs is out of reach, so a fetch waits at most 10 s (`APNsTokenClient.tokenWait`, the
  control client's reply wait) and then fails as `APNsTokenError.timedOut`, which leaves the
  registration owed as any failed attempt does. A fetch holds `PushTokens`' lock, which the
  switch's clean-up and the logout's token deletion wait for. The logout waits at most 20 s for
  the network in all (`PushRegistrar.logoutUnregisterWait`, Android's unregister wait): the
  token's deletion gets what the unregister left of it and is left owed past that, where Android
  waits for Firebase without a limit of its own.
- **Availability.** Android needs a Firebase configuration and a usable Google Play services and
  shows the switch as unavailable without them. APNs is part of iOS and the app is signed with
  `aps-environment`, so `BackgroundDeliveryAvailability()` is always available; a device that
  cannot get a token fails at the fetch, which leaves the registration owed, as any failed attempt
  does.
- **Notification permission.** Android's runtime permission (API 33+) can be asked for again until
  it is granted, and `MainActivity`'s launcher raises the dialog while it is started. iOS asks once
  per install: the request is needed while the user has not decided (`notDetermined`), and
  `NotificationPermissionRequester` raises `requestAuthorization([.alert, .sound])` itself once the
  app is in the foreground. Android's blocked notifications are a denied authorization, and its
  messages channel set to off is the alerts turned off; provisional and ephemeral authorizations
  allow posting.
- **Local notifications.** Android posts one notification per kind on its messages channel, with
  a fixed id and group each, the fixed text as the title, and a content intent with the routing
  token. iOS posts one local notification per kind under a fixed identifier (`nyx.kind.chat` and
  so on) and a thread of its own (`com.nyx.nyxchat.notification.chat` and so on), the fixed text
  as the body with an empty title, as the extension writes a wake alert, and the kind in
  `userInfo` (`nyx.kind`), which the tap routes by (`NotificationRouteHandler`); never `nyx.kinds`, which marks a wake
  alert for the extension. An alert has the default sound and an active interruption; an update
  within 30 minutes, Android's `setOnlyAlertOnce`, and a wake in the foreground, Android's
  `setSilent`, have no sound and a passive interruption. The center answers asynchronously, so
  the notifier's calls return at once and run one at a time after, in the order they were made.
  A push wake is the extension's alert, not one of these (One alert for every kind); clearing a
  kind also takes it out of the push state's `kindsShown` and takes off the screen every wake
  alert that shows only cleared kinds. One that shows another kind too stays, since a delivered
  alert cannot be edited.
- **Payload decoding.** `p` decodes as `java.util.Base64.getUrlDecoder()` decodes it, ignoring the
  unused low bits of its last character, where `Base64Url` refuses them, so a `p` Android opens
  opens on iOS too. `v` and `p` are read only as text values of the APNs payload, as every value
  of the FCM data map is text.
- **Zeroing.** The wake's plaintext is zeroed once its kinds are read, as Android zeroes its
  array, and the key bytes handed to the Keychain go from a buffer of the call's own, zeroed after
  it. The key the Keychain hands back is in a buffer Security allocated, released but not zeroed,
  and a new key is a CryptoKit `SymmetricKey`, whose storage is CryptoKit's to clear.
- **HTTP client.** Android's one OkHttp client is one `URLSession` on iOS (`PinnedSession`): an
  ephemeral configuration with no cookies, cache or credential store, Android's 30 s timeouts as
  the request timeout, no wait for connectivity, and `User-Agent` and `X-Requested-With` on every
  request. The user agent is `Nyx-iOS/<version>`, where Android's is `Nyx-Android/<version>`.
  URLSession has no separate connect and write timeouts; its request timeout is an idle timeout,
  which an open socket does not reach, as the mediator pings every socket every 20 s. It follows
  no redirect, for any request (the directory fetches, a WebSocket upgrade): its delegate answers
  `willPerformHTTPRedirection` with nil, so a `3xx` is the request's response, which the directory
  fetch maps onto `directoryUnavailable` as any other status it does not take, and a socket upgrade
  fails as one the mediator refused. The pins are checked for the pinned hosts only, so a followed
  redirect would carry the request to a host nothing pins. OkHttp follows redirects by default, so
  Android's client follows one off the mediator host. `PinnedSessionTests` and the directory's
  `a redirect is not followed: the 302 maps onto directory unavailable and nothing else is asked`
  pin it. Android
  follow-up: `followRedirects(false)` and `followSslRedirects(false)` on the mediator client.
- **Blob HTTP.** Android's blob client is an OkHttp client of its own; iOS's is a `URLSession` of
  its own (`BlobHttpClientFactory`): ephemeral, with no cookies, cache, credential store, extra
  headers or URL protocols, whatever configuration it is given, and a delegate per task that checks
  the pins with `ServerTrustPinning` and refuses every redirect, so a `3xx` comes back as the
  response. A connection `URLSession` reuses meets no trust challenge again, so the session is
  shared with nothing else, and `BlobHostGuard` refuses any origin but the two blob hosts, and a
  blob host with no pin, before a connection opens. It has no connect timeout: the request timeout,
  30 s, bounds the connect as it bounds a read or a write that stops; OkHttp's 15 s connect timeout
  is kept as a constant only. Its resource timeout is the system's seven days, as OkHttp sets no
  call timeout. `URLSession` may send an idempotent request (the GET, the status query) again on a
  fresh connection when a reused one turns out closed, where OkHttp, with
  `retryOnConnectionFailure(false)`, fails the call. Every request asks for `Accept-Encoding:
  identity`, so the system's decompression has nothing to undo between the bytes counted and the
  bytes written. A PUT goes as the request's body through `bytes(for:delegate:)`, since
  `upload(for:from:)` adds headers of its own, and its range, at most 8 MiB, is read into memory,
  where OkHttp streams it from the file. The `Range`, `Content-Range` and `Retry-After` numbers are
  ASCII digits, as Android's `[0-9]`; a header that came more than once reaches the client joined with
  commas, where OkHttp's `header()` reads the last, and then reads as absent. `BlobUrlPolicy` also
  has no `gcs` URL to check any more: every request is built from a handle on the pinned mediator
  origin. No line of the client names a URL, a handle, a token or a blob id; a refused chain gets
  `ServerTrustPinning`'s security line, which names the host.
- **Blob pins.** Android's debug build enforces the blob pins only for a host whose config asks
  for it; iOS enforces them in every build, as its session does
  (`NetworkConfig.shouldEnableCertificatePinning()`). The pins are read once, as the client is
  built: a host with no valid pin left gets a security line and is refused.
- **Attachment files.** Android keeps `attachments/` and `tmp/` in `noBackupFilesDir`; iOS keeps
  them in Application Support, each excluded from backups (`isExcludedFromBackup`) and created
  with `completeUntilFirstUserAuthentication` protection, which the files in them take, so a
  transfer can go on while the device is locked, once it was unlocked after the start. Both get
  the two again once per process, before the first file. A file is named by a fresh lower-case
  UUID, never by the name the user picked. This class is what Android's credential-encrypted
  `noBackupFilesDir` gives, and not the `NSFileProtectionComplete` that nyx-android's attachments protocol names
  for iOS ciphertext: under `complete` every open(2) fails from about 10 s after a lock, so a
  background upload or download or a blob received while the phone
  sits locked could not read or write its file, as the Navia store could not open its own (Navia
  store, above). The files are ciphertext whose keys sit in the encrypted database, and
  class C still keeps them unreadable until the first unlock after a boot.
- **Picked sources.** Android reads a pick through `ContentResolver` and keeps its grant with
  `takePersistableUriPermission`; iOS reaches a pick through the `AttachmentSources` port, and the
  inspector reaches the video probe through `VideoLengthProbe`, where Android's calls
  `VideoTranscoder.probe`.
- **Image decoder isolation.** Android decodes a peer's image or thumbnail in
  `IsolatedImageDecoderService`, a service in an `isolatedProcess` with no permissions, bound for
  the decodes and sent the bytes and the request through pipes, so a crash, a hang or an exploit
  of the platform decoder stays in that process, which the app unbinds. iOS gives an app no process
  of its own to start, so `HardenedImageDecoder` runs the same `ImageDecodeEngine` in the app's
  process, on a worker thread of its own, one decode at a time, behind the same checks, all made
  before ImageIO decodes a pixel: the request (a target within 1 to 16 384 px on a side and
  50 MP, a thumbnail JPEG only), the byte cap (16 MiB, 2 048 bytes for a thumbnail), the first
  bytes sniffed as the JPEG or PNG the request names, so no HEIF, WebP or GIF of a peer reaches
  ImageIO (a link preview's picture, which this device fetched itself, may also be a WebP, read
  for its first frame only: `ImageSource.ofLinkPreview`), the
  header read by Nyx's own code (`JpegFrame`, the PNG's IHDR, the WebP's first chunk) within 16 384 px on a side and 50 MP
  (128 px for a thumbnail), and ImageIO's own reading of that header, without a pixel, as one
  image of those dimensions. It then decodes with `CGImageSourceCreateThumbnailAtIndex` and
  `kCGImageSourceThumbnailMaxPixelSize` straight to the output size, and draws that into an 8-bit
  sRGB bitmap of its own, so no metadata, colour profile or embedded thumbnail of the source comes
  out; an image larger than the request is `undecodable`, as Android's bad reply is. What iOS
  gives up: a crash inside ImageIO ends the app, and a hung decode cannot be stopped. After 5 s the
  caller gets `TIMEOUT` and the worker runs on to its end, its image dropped, while the next decode
  starts at once on a worker of its own, as Android's binds a fresh process. A caller that stops
  waiting gets a cancellation at once, its worker left behind the same way. Android ends the
  process of a decode it gave up on, so at most one decode is ever alive there; iOS keeps at most
  two workers alive, the decode's own and one left behind, and a decode that finds two left
  behind starts its worker once one of them ends, within its own 5 s, so decodes that hung or lost
  their caller never pile up their bytes and pixel buffers in memory. `DecodeFailure` has no
  `BAD_REPLY`, `SERVICE_DIED` or `UNAVAILABLE`, which only a process can cause.
- **Attachment image loader.** Android loads attachment images through Coil, with its own
  fetcher, keyer, decoder and interceptor, the disk cache off for them, and every other image
  through Coil's defaults. iOS has no image library: `AttachmentImageLoader` is the whole loader,
  for attachment images only, with `AttachmentMemoryCache` as its one cache, an `NSCache` costed
  by each image's bytes up to a tenth of the device's memory and 256 MiB, which the system also
  empties under memory pressure, and no disk cache at all. A cached image scaled down serves no
  larger request; one decoded whole serves any.
- **Animated images.** Android plays an animation without a platform decoder on the peer's bytes in the app's
  process: `AnimationFrames` cuts the sanitised GIF, WebP or APNG into one-frame stills (an APNG's `fdAT` turned
  into `IDAT`, the CRCs computed again), each still is decoded by the isolated decoder as
  `DecodeKind.ANIMATION_FRAME` two frames ahead, and `FrameAnimationDrawable` composites the pixels with each
  frame's disposal and blend; a frame that is late or fails leaves the last good one on the canvas. iOS has no
  process to decode in, so `CGAnimateImageDataWithBlock` plays the sanitised bytes in the app's process, behind
  `AnimationImageIOCheck`: the image source is created with the sanitiser's type as a hint and refused unless
  ImageIO reports that type (GIF, WebP or PNG), refused when ImageIO's canvas is not the sanitiser's, and refused
  above 2 048 frames, the cap `AnimationFrames.MAX_FRAMES` is on Android. The residual risk, a flaw in ImageIO's
  decoder reached with bytes the sanitiser passed, is stated in `SECURITY.md`. Both apps play a canvas of at most
  4 MP and show the first frame of a larger one.
- **Attachment players.** Android plays a video or a voice note with Media3's ExoPlayer, over a
  progressive media source of `BlobDataSource`, with video and audio renderers only. iOS plays it
  with `AVPlayer`, over an `AVURLAsset` of `nyx-attachment:<id>`, a scheme only
  `BlobResourceLoader`, the asset's resource loader, serves: each loading request reads a
  `BlobDataSource` of its own, decrypted as it reads, and gets its bytes in pieces of 64 KiB.
  Nothing is written to a file and nothing caches the plaintext, but AVFoundation keeps what it
  read in memory while the player holds its item. Android's audio attributes are
  `AVAudioSession`'s category `.playback` with the mode `.spokenAudio` or `.moviePlayback`; the
  session is let go of, with `notifyOthersOnDeactivation`, once no player is held, where Android's
  audio focus goes with the player. `setHandleAudioBecomingNoisy` is a pause on the route change
  `oldDeviceUnavailable`. iOS has no capture policy to set: no other app can record the playback,
  and the system's screen recording can, as `ALLOW_CAPTURE_BY_SYSTEM` allows. The player plays on
  this device only (`allowsExternalPlayback` off, so no AirPlay) and nothing publishes
  now-playing information, as Android has no media session. A load the player cancels cancels the
  task that serves it, which ends a wait for a download.
- **Export directory.** Android keeps the copies in `cacheDir/export/`; iOS keeps them in
  `Application Support/tmp/exports/`, inside `AttachmentFileStore`'s `tmp/`, excluded from
  backups and created with `complete` protection (`ExportDirectory.fileProtection`): a copy is made
  and handed over while the device is unlocked, and once it locks nothing opens it until the next
  unlock. Every copy is deleted when its hand-off ends, at the lock, after a PIN, at a logout and at
  the start of the next process (`ExportDirectory.emptyAtStart(_:)`, which `ProcessStart` runs). A copy's 10 minutes
  are on the continuous clock, which counts through sleep, for Android's `elapsedRealtime`. The
  document "Save to device" hands the picker is made there too, in a folder of its own named at
  random, so it can carry the name `SavedDocuments` gives it.
- **Sharing an export.** Android hands a copy to another app as a `content://` URI of
  `ExportFileProvider`, with a read grant for one intent: `ACTION_VIEW` for "Open with",
  `ACTION_SEND` through the chooser for "Share". iOS has neither intents nor content URIs: both go
  through the share sheet (`UIActivityViewController`), its one item an `ExportItemSource`, which
  hands over the copy's file URL, typed by the claimed type (`public.data` for a type the system
  does not know), with no subject or text, and only while `ExportDirectory.isServable(_:)` says
  so, as the provider serves only what this process tracks within its 10 minutes. "Open with"
  leaves out the system activities that keep or send the file rather than open it (copy, print,
  Photos, Save to Files, contacts, reading list, AirDrop, Mail, Messages, the social services,
  markup and SharePlay; Save to Files by its identifier,
  `com.apple.DocumentManagerUICore.SaveToFiles`, as UIKit has no public constant for it, so a
  rename in a later iOS would bring it back); "Share" leaves out nothing. The share sheet still lists other apps' share
  extensions under "Open with", which Android's `ACTION_VIEW` would not, and it gives no read
  grant to revoke: an app that took the file has its own copy. The hand-off ends once the sheet is
  gone, which deletes the copy at once, where Android's ends when the other app returns: after an
  activity that completed or the sheet dismissed, not after an activity the user cancelled, which
  leaves the sheet up to pick another. The sheet shows over the topmost view controller, one at a
  time; one UIKit does not present, as over a view controller that is presenting another, ends
  its hand-off at once, and one released without its completion, as after a dismissal in code,
  ends it then.
- **A video's Open with.** Android starts `ACTION_VIEW` on the video, which the device's default
  player plays. iOS plays it in the system player (`AVPlayerViewController`, `VideoPlayerExport` and
  `SystemVideoPlayerPresenter` behind `VideoPlayerPresenting`) over the same copy, which a
  `VideoPlayerRequest` serves only while `ExportDirectory.isServable(_:)` says so. The player
  reads the file and nothing else: no picture in picture, which would outlive the sheet, no
  external playback and no now-playing information. The hand-off ends once the player is
  dismissed, or UIKit did not present it, or it was released, and the copy goes with it. The app
  lock takes the player down (`ExportPlayerCleanup`, before the export directory is swept), so the
  decrypted video never shows above the PIN screen. The app's own players are paused while it
  shows, and the audio session is `.playback` / `.moviePlayback` meanwhile; it is let go of
  after, so other apps' audio resumes, only when the app holds no player of its own. A video's "Open with" is the only one that does not go to the share sheet: a tap on a
  video in the chat still opens the app's own viewer, as on Android.
- **Media quality.** Settings, Chats, Media quality: Standard or HD, kept as
  `media_quality` in the encrypted preferences of the auto-download settings
  (`MediaQualityRepositoryImpl`), Standard until the user chooses, an unknown or missing entry read
  as Standard, and cleared by a device wipe with the rest. `MediaEncodings` maps the level as
  Android's does: Standard is a 2 560 px photo at JPEG 82 and a 1 280 px video up to 3 Mbit/s, HD a
  3 840 px photo at JPEG 92 and a 1 920 px video up to 6 Mbit/s (the 95 MiB budget still lowers a
  long video's rate). `ItemPreparer` reads the level once when a preparation starts, for direct and
  group conversations only: a whistle thread is always Standard, an HD photo that comes to more
  than 10 MiB is encoded again at Standard, and a level that cannot be read ends the pass with a
  retry rather than a silent Standard. The camera's kept frames are sampled by the same level
  (`CapturedFrames`). The level is read after the session check.
- **Saving on the device.** Android creates the document with SAF's `CreateDocument`, named and
  typed as `SavedDocuments` says, and the exporter writes the plaintext into its output stream.
  The iOS document picker exports a file that exists (`UIDocumentPickerViewController(forExporting:
  asCopy: true)`), so `DocumentPickerExport` first writes the item into a document of its own in
  the export directory, through the same `AttachmentExportRepository.save`, then the picker copies
  it where the user picks, and the document is deleted once the picker is gone, whatever happened
  there. So on iOS the plaintext rests in `tmp/exports/` while the picker is open, which the lock
  sweeps. A cancelled picker answers no result, where Android's cancelled `CreateDocument` never
  starts the save, and so does a picker UIKit does not present, a second one while one is up, and
  one released without the user's answer, as after a dismissal in code: Android's contract always
  returns, and the document never outlives the picker.
- **Request log.** Android's `LoggingInterceptor` logs the full URL, each header with its value
  (but five it redacts) and, in a debug build, a body under 4 KiB. A blob URL carries a blob id in
  its path and a signature in its query, so `NetworkLogging` writes the scheme, host and port of
  the URL, the header names and no body, and a failure by its error code. The timing line of a
  request over 1 s is Android's.
- **WebSocket.** OkHttp's WebSocket is a `URLSessionWebSocketTask` (`URLSessionWebSocketTransport`).
  What the task does not do as OkHttp does, the transport adds: a send queues and returns at once,
  refused once the socket is closing, and over 16 MiB queued it closes the socket with 1001; a
  ping goes out every 30 s and a socket whose ping got no pong by the next fails, with OkHttp's
  message. URLSession reads frames of up to 1 MiB unless told otherwise, and OkHttp reads any
  size; the transport reads up to 5 MiB, the 5/4 of the mediator's 4 MiB message cap that a
  client which caps what it reads needs. A frame over it fails the
  socket.
- **Reconnect waits.** `ReconnectBackoff` doubles from 1 s to 30 s and spreads each wait 25 %
  either way, as `reconnectDelayMs` does, and counts its attempts in an `Int32` that wraps as Kotlin's
  `Int` does, with Kotlin's shift of the low five bits.
- **Mediator endpoint.** Android builds the WebSocket URL and the mediator DID into `BuildConfig`
  from the `.env` of its checkout. iOS reads them from `Info.plist` (`NyxMediatorWebSocketURL`,
  `NyxMediatorDID`), filled from the build settings of `Config/Mediator.xcconfig`, which is not
  committed either and which `Config/Base.xcconfig` includes; without them there is
  no `MediatorEndpoint`, and the socket does not dial. The endpoint's description and mirror name
  the origin only.
- **Connectivity.** Android reads the active network from `ConnectivityManager` and counts Wi-Fi
  and cellular networks with internet; iOS reads the path of an `NWPathMonitor` and counts every
  interface but loopback, so a wired Ethernet or a VPN-only path has an interface on iOS where
  Android finds none. A satisfied path is Android's validated network, and a path the system
  neither reports satisfied nor down (`requiresConnection`) falls back to the HTTP check. A path
  unsatisfied for a reason other than `notAvailable` (cellular or Wi-Fi denied to the app, local
  network denied, an inactive VPN the traffic must take) is Android's blocked network. The process
  lifecycle is `UIApplication`'s foreground and background notifications. The HTTP check is a
  `HEAD` of `https://www.google.com` with 8 s, as Android's, without Android's `Connection: close`,
  which URLSession reserves.
- **Socket manager.** Android launches each delivery ACK in a coroutine of its own; iOS queues them
  for one ACK sender task, so they leave in the order dispatch settled their deliveries. Android's
  log lines name a message, a delivery or a DID by a redacted prefix; iOS's carry no id, DID or
  content at all: a line counts ids, names a message type, or names a failure by its kind, and the
  emoji Android's lines start with are left out. Navia's unpack errors reach Android's decode stage
  as exceptions it sorts by class; on iOS `NaviaManager` hands the socket a closed Navia as
  `MediatorUnpack.naviaClosed` and any other failure as its kind (a fault of the frame, Navia's
  `UnpackingError`, or not) and name (`MediatorUnpackFailure`). Calls are out of scope, so no
  engaged call keeps the socket wanted in the background, and the dial loop pauses there without
  exception.
- **Liveness monitor.** Android observes `ProcessLifecycleOwner`'s `ON_START` and `ON_STOP` and
  registers a default-network callback with `ConnectivityManager`. iOS takes
  `willEnterForegroundNotification` and `didEnterBackgroundNotification`, and reads the default
  network from the paths of an `NWPathMonitor` (`PathMonitorDefaultNetworkSource`), out of which
  `DefaultNetworkTracker` makes Android's reports: a new handle for a usable path of another
  network, a loss for a path that is down, and the blocked status from a path the system
  withholds from the app. Android's `ConnectivityManager` gives each network a `Network` handle
  of its own, so a move from one Wi-Fi to another is an `onAvailable` there, and the manager closes
  the socket and dials again; an `NWPath` has no such handle, so iOS tells one network from another
  by `DefaultNetworkIdentity`: the first interface's name, index and type, and the path's gateways
  (`NWPath.gateways`). The same interface through gateways that share none with the current
  network's is a new network; a gateway coming up beside the current one (IPv6 beside IPv4), or a
  path that reports no gateway for a while, is the same network, and the gateways last reported
  stay the ones a later path is compared with. Two Wi-Fi networks on the same interface whose
  routers share an address (192.168.1.1 on both) still look like one network on iOS, where
  Android reports a new one. Android's process keeps running in the background, so a socket opened in
  the foreground carries on until the session closes (decision B). iOS suspends the process once
  its background time runs out: `ApplicationLifecycleSource` begins a background task as the app
  leaves the foreground, and when it expires the monitor closes the socket cleanly, so the mediator
  queues deliveries instead of writing them to a socket nobody reads; the next return to the
  foreground passes on the network and its blocked status as the system reported them meanwhile,
  and connects again.
- **Forward hints.** Android packs the hint in a child coroutine; iOS packs it in a task of its
  own, so the grace bounds the send even for a Navia call that does not stop when cancelled. A
  hint not ready in time is cancelled and left out, as on Android.
- **Advertise writer.** Android serialises the advertises of a DID on a `Mutex` per DID; iOS on
  `KeyedSerialExecutor`, keyed on the DID's UTF-8 bytes, which hands the turn over first come,
  first served and drops a waiter cancelled before its turn, as `Mutex.withLock` does. Android
  launches `advertiseLater` on `@WebSocketScope`; iOS runs it in a task of its own. Android's
  `MediatorControlClient.request` throws only for an empty `requires`; iOS's throws a
  `MediatorControlError` for it, which the writer, always asking for `push/1`, never gets, and the
  writer fails closed on any error it throws with Android's "Failed to send AUTH message". Android
  logs a failed advertise with
  its exception; iOS logs the error's type only, as its description can carry the DID.
- **Re-advertise pass.** Android takes a permit of a `Semaphore(4)` before it launches each
  advertise; iOS adds each advertise to a task group once fewer than four are in flight, checking
  the connection first as Android does. Advertises in flight begin in any order among themselves,
  so the list's priority holds window by window, as on Android, and the tests check it that way.
  Android collects `turnedOn` into a conflated channel from a child started before the first pass;
  iOS takes the `turnedOn` stream before the first pass, and the stream keeps the newest signal not
  yet taken (`BackgroundDeliverySettingRepository.turnedOn`), so a switch turned on during a pass
  gets one more pass after it, and cues during a pass merge into one.
- **Socket repository.** `awaitConnected` waits for `observeIsConnected()` to report true with
  `withTimeoutOrNil` on the repository's clock, as Android's `withTimeoutOrNull` waits on the
  `StateFlow`. The domain's budgets stay milliseconds (`Int64`), as Android's, and become a
  `Duration` at the manager.
- **Socket starter.** Android's `WebSocketInitializer` launches its observers in `init` on the
  injected `WebSocketScope`; iOS's `start()` launches them as tasks of their own, so building one
  starts nothing, and `cleanup()` cancels them. It takes as closures what Android takes as
  `dagger.Lazy`. Kotlin's `collectLatest` is `collectLatest(_:_:)`, which cancels a run and awaits
  it before the next value's run starts, and `combine` with `distinctUntilChanged()` is one stream
  of both states' changes that acts once both are known and drops a decision equal to the last.
  A connection's sweep is a task group, Android's `coroutineScope`; the roster and failed-message
  replays throw only a cancellation, which ends that sweep. The log lines are Android's without
  the emoji, and a failure is named by its type.
- **Pin validator.** `CertificatePinningValidator` checks the configuration with Android's
  messages. Its `testConnection`, which opens a connection to read a chain's pins, is not ported:
  nothing calls it.
- **App language.** Android sets the app locale with `AppCompatDelegate.setApplicationLocales`,
  and `NyxChat.initializeLocale` sets it again from the saved `language_code` at each app start.
  iOS sets NyxL10n's `Localizer.preferredLanguage` (`LocaleManager`), which the localizer keeps in
  the app group's defaults, so the next launch and the notification service extension show the
  language without a restore; the code the language repository saves stays in `SecurePreferences`,
  as on Android. The codes are Android's (`sr`, `zh`), mapped to Apple's localizations (`sr-Latn`,
  `zh-Hans`); a tag is read like `LocaleListCompat.forLanguageTags` reads it, case-insensitive and
  falling back from script or region to the language (`SR`, `sr-Latn`, `zh-CN`); an empty code
  clears the pick, so the app follows the system, and a code the app does not ship shows English, the strings of Android's default `values` folder. `clearUserData`
  removes the saved code and leaves the localizer's pick.
- **Letter avatars.** Android draws a `Bitmap` with `Typeface.DEFAULT_BOLD` (Roboto Bold); iOS
  draws a `CGImage`, 8-bit RGBA in sRGB, with the system's bold font, placed by Android's rules
  (centred on the advance width, the baseline from the font's ascent and descent), so the glyphs
  and their metrics differ. Both keep the last 50 avatars in memory, keyed by seed and size, and
  neither writes one to disk. Where Android's drawing throws and its catch answers null, iOS
  answers nil: a size that is not positive or is beyond Kotlin's `Int`, and a seed whose Java
  `hashCode` is `Int.MIN_VALUE` (its `abs` stays negative, so the colour index is -8), such as
  "polygenelubricants". A word whose first code unit is half of a surrogate pair (an emoji) gives
  no initial here, where Android's `take(1)` keeps the half and draws it. The palette is its own
  list of twelve fills, no longer the design system's avatar palette.
- **Recent contacts' participants.** Android's repository reads the participants column with Gson
  straight into `Participant`, so an entry with a field that does not read (an unknown role, a
  missing name) fails only where the repository touches it, and its catch skips the conversation.
  iOS reads the column with `ConversationMapper`'s reader, the conversation list's, and one entry
  that does not read leaves the conversation with no participants: it adds nobody to the recent
  contacts or the people search, also where Android's would still add the other participant.
- **Contact letters.** The contacts group by the uppercase of their name's first code unit, as on
  Android, and no two groups have letters Swift's `==` takes for one, so a letter keys a list
  section on both platforms. A name that starts with an emoji or a mathematical letter starts with
  half of a surrogate pair, which a Swift string cannot hold, so its letter is U+FFFD: every such
  name shares one group with the names that start with U+FFFD itself, where Android gives each
  lone half, and U+FFFD, a group of its own. A letter and a singleton that decomposes to it (K and
  the Kelvin sign, Å and the Angstrom sign) are one group under the smaller unit's letter, where
  Android's are two. The groups are ordered by their smallest code unit, so the U+FFFD group sits
  where Android's first surrogate group does.
- **View model jobs.** Android launches a view model's work in `viewModelScope` on the main
  dispatcher; `BaseViewModel` runs each job in a `Task` on the main actor and keeps it, and
  `clear()`, which the composition root calls when the screen leaves for good, cancels them all,
  refuses later ones and calls `onCleared()`, as the `ViewModelStore` does. Releasing the view
  model cancels its jobs too. Android's main dispatcher is `Dispatchers.Main.immediate`, which runs
  a job up to its first suspension inside the call that launched it; a `Task` starts a main-actor
  turn later. So where a guard rests on that first part, the view model does it before launching
  the job: the change-PIN keypad's `isLoading`, set inside the sixth digit's press, so a key
  pressed next is ignored as on Android, and a mismatch's shake; the welcome screen's
  `isLoading`, which disables "Set up" within the tap; and the language pick's closed modal and
  moved selection. A `CancellationError` ends a job quietly, as Android rethrows a
  `CancellationException`, and the PIN save of `PinSetupViewModel` rethrows
  it and leaves the state as it was, where Android's `catch (e: Exception)` also catches the
  cancellation and records it as an error.
- **Error banner queue.** `ErrorHandlerImpl` hands each error to one reader of `errorEvents` and
  holds up to 64 for a reader, as Android's buffered `Channel` does, and drops an error handled
  while 64 wait. `toAppError()` has no `SecurityException`, `IllegalArgumentException` or
  `SQLiteException` case, which have no Swift error type; the data layer reports those failures as
  `AppError`s already. It also takes a `URLError` of an unreachable network as a network error,
  Java's `UnknownHostException`, `ConnectException` and `SocketTimeoutException`.
- **Language pick.** Android keeps the picked language in a `SavedStateHandle`, so the pick
  survives the activity being recreated for the new locale. On iOS a language change redraws the
  screen in place and the view model lives on, so the pick is in its state only.
- **Screen start.** Android loads the welcome screen's languages in `WelcomeViewModel`'s `init`,
  and reads the biometric state and kind in `BiometricsScreen`'s first composition (`remember`).
  iOS does both as the screen first appears (`onAppear()`), and building the view model or the
  screen reads nothing: SwiftUI runs a screen's initializer on every evaluation of its parent and
  keeps only the first `@State` value, so the dropped ones would load, ask `LAContext` and show a
  failed load's banner too.
- **Onboarding back.** Android's onboarding screens swallow the back press with a `BackHandler`,
  and have no app bar. The iOS ones, the welcome screen too, hide the navigation bar
  (`.toolbar(.hidden, for: .navigationBar)`), so no empty bar sits above them, and its back button
  (`onboardingStepChrome()`), which turns off the edge swipe back, so there is no way back either.
  The change-PIN screen hides the bar and draws its own back button, as Android has no app bar
  there, and takes VoiceOver's escape gesture as the back press.
- **Welcome spacing.** Android draws edge to edge, so its 53-point "status bar space" above the
  header and the 80 points under "Set up" are measured from the screen's top and bottom, status
  and navigation bars included. iOS measures the same spacings from the screen's edges: inside the
  safe area it leaves the spacing less the safe area's inset (`EdgeToEdge.spacing`, which the
  login screen's spacings take too), so the
  header sits 53 points below the top of a screen whose status bar is 20 points tall, and the
  button 80 above the bottom, past the 34-point home indicator. Where the inset is larger than the
  spacing, as the 54 to 62 point status bar of an iPhone with a Dynamic Island is, nothing is left
  and the header sits just under the status bar, the difference lower than Android's, since the
  content stays out of the status bar.
- **Biometric state and prompt.** `LocalAuthenticationBiometricsDevice` maps `canEvaluatePolicy`
  onto Android's `BiometricManager` codes by the table of NyxSecurity's `BiometricsRepositoryImpl`,
  a locked-out sensor included, which both report as available. The prompt has no title of the
  app's own, as iOS names the app itself, and no fallback button, so it asks for a biometric only,
  as Android's `BIOMETRIC_WEAK` prompt does. iOS has no public way to open the Face ID or Touch ID
  enrolment, which Android's `ACTION_BIOMETRIC_ENROLL` opens, so "Go to Settings" opens the app's
  page in the Settings app. A locked-out sensor reads as available, so the prompt is offered, and
  its start then fails with `biometryLockout`; Android's prompt reports a lockout through
  `onAuthenticationError`, so iOS reports that refusal as the same error, not as "Failed to start
  biometric authentication". The setup screen words every such error with
  `biometric_error_authentication_failed`: LocalAuthentication's own text follows the phone's
  language, not the one picked in Nyx. Android's state for a prompt it
  could not build (`biometric_error_not_available`) has no iOS case: `LAContext` always builds
  one. The screen reads the state again each time the app becomes active, where Android reads it
  on each resume of the screen (`repeatOnLifecycle(RESUMED)`); coming back from the Settings app is
  both.
- **PIN mismatch cues.** Android performs `HapticFeedbackType.LongPress` twice; iOS plays
  `.sensoryFeedback(.impact)` twice, 150 ms apart, as Android does. The shake runs Compose's
  keyframes as a SwiftUI keyframe animation, and the rejection is announced at high priority,
  Android's assertive live region.
- **Screen accessibility.** Android's `onClickLabel` is the VoiceOver hint of the same control, its
  `stateDescription` the control's value, and the consent checkbox's `Role.Checkbox` the toggle
  trait. A language row's `selectable(role = Role.RadioButton)` is the selected trait on the
  selected row, which VoiceOver says, and "Not selected", its `stateDescription`, as the value of
  each other row; the selected row has no value, so it does not say "Selected" twice. SwiftUI has
  no radio role, and the list's `selectableGroup()` is a container named by the sheet's title.
- **Modal blur.** Android blurs the screen behind a modal with `Modifier.blur(20.dp)`; iOS blurs it
  with `ModalBlur.radius(displayScale:)`, the radius that matches Compose's blur in points, on the
  onboarding and login screens alike.
- **Display name limit.** Android drops an edit of the "About you" field that would take the name
  past 50 characters in `onValueChange`; iOS lets the text field change and puts the name back,
  counting the 50 in UTF-16 code units, as Kotlin's `length` does.
- **Welcome carousel.** Android scrolls a `LazyColumn` with `animateScrollToItem` and checks for
  the end of the list in its layout info; iOS works out the same offsets from the items' size and
  spacing (`CarouselAutoScroll`), scrolls with Compose's default `spring()`, and waits for it to
  settle before the 2000 ms rest.
- **Message repository.** Android keeps a conversation's send queue, a `Mutex`, for the life of
  the process; `MessageRepositoryImpl` keys its queues in a `KeyedSerialExecutor`, which drops a
  conversation's queue when its last send leaves and orders the sends the same way (see Locks).
  The settles Android runs under `withContext(NonCancellable)` run in a task of their own that the
  repository waits for, which the caller's cancellation does not reach. The repository reaches Navia through `MessageNavia`, an internal
  protocol `NaviaManager` conforms to, so its tests can fake it, where Android's mock the class.
  `editMessage` and `deleteMessage` write only the content (`MessageStore.updateContent`), where
  Android's write the whole row back through `MessageDao.updateMessage` (Room's `@Update`): there a
  status move that lands between their read and their write, a `delivered` receipt or the send's
  own `SENDING` settle, is undone; here the status moves only by compare-and-set
  (`MessageRepositoryImplReceiptRaceTests`, "a receipt that lands while a message is edited" and
  "... deleted"). Android follow-up: the same column-only UPDATE for the edit and the delete. A
  resend cancelled once its claim has committed settles the row back to `FAILED`: Room can resume
  the claim with the cancellation, while GRDB hands it back, so the repository checks for a
  cancellation right after a claim it won (`MessageRepositoryImplOutboxTests`, "should settle a
  resend cancelled while it claims the row").
- **Screen privacy.** Android sets `FLAG_SECURE` on the activity's window while the "Screen
  security" switch is on, which it is by default in every build (`applyScreenCaptureProtection`),
  on the call activity's, and on each dialog's (`SecureDialogWindow`), so screenshots,
  screen recordings, the recents thumbnail and external displays show the app blank; a view-once
  item keeps the flag on whatever the switch says. iOS follows the same switch (`ScreenSecurityStore`,
  `ScreenSecurityModel`), and `ViewOnceCaptureGuard` stays forced. The secure text field canvas that
  blanks screenshots was not adopted: it relies on the field's private view hierarchy, Apple's
  engineers advise against `isSecureTextEntry` for it, reports say it broke on iOS 18, and the whole
  app's navigation, sheets and keyboard would have to live under it. iOS cannot block a screenshot, which the app only learns of afterwards, so a
  screenshot shows the screen as it is. Where Android's `FLAG_SECURE` is what lets "shown only"
  hold for an invite code, the Generate code tab marks the code as exported when it hears
  `userDidTakeScreenshotNotification` with a code on screen
  (`QrGenerateViewModel.onScreenshotTaken()`), so a screenshot of a code never verifies a
  contact. `privacyCover(isEnabled:)` draws `PrivacyCoverView`, the
  background and the logo, over the app whenever the scene is not active, which takes in the app
  switcher's snapshot and the moments a system alert, Control Center or the Face ID prompt sits over
  the app, and whenever the scene is captured (`sceneCaptureState`: a recording, mirroring or
  AirPlay), so a recording or an external display shows the cover. VoiceOver skips the covered
  app. The switch turns it off (`isEnabled`), in every build. The capture
  state reaches the cover one main-actor turn after its view is in a window; until then it counts
  as captured, so the cover is up from the first frame and an app opened during a recording never
  draws uncovered, where `FLAG_SECURE` is set before the window's first frame. The cover is a window
  of its own per scene, above alerts, shown by the scene's `willDeactivate` before SwiftUI reports
  the phase, and hidden again by its `didActivate` unless the phase or a capture still covers it, so
  a resign the phase never followed cannot leave it over the lock screen's keypad; the lock screen
  and every other screen draw under it, and nothing in it depends on the lock state. The app has one
  scene (`UIApplicationSupportsMultipleScenes` is off), and each scene that ever opens makes its
  own cover. The share extension, which shows a spinner and one line, blanks its view while it is not
  active (`NSExtensionHostWillResignActive`, undone by `NSExtensionHostDidBecomeActive`); the host app's own content in the snapshot is the host's.
- **App lock deadline.** Android measures the deadline on `elapsedRealtime` and follows
  `ProcessLifecycleOwner`'s `onStart` and `onStop`; iOS measures it on `ContinuousClock`, which
  also counts through the device's sleep, and follows `AppLockLifecycleSource`, the port NyxAppCore
  drives from the foreground and background notifications (`ProcessAppLockLifecycle` over
  `ApplicationProcessLifecycle`). iOS suspends a process
  soon after it goes to the background, so the deadline timer may not run at all; past the
  deadline `isSessionUsable` reads false whether or not it ran, and the next check (the return to
  the foreground, the socket's dial or frame, an entry point) locks. `AppLockBackgrounding` keeps
  the wall time beside the monotonic instant, and the observer writes it to an
  `AppLockBackgroundStore` as the app leaves, clears it after the check at its return, and reads
  what a previous process left there as it starts (`backgroundedBeforeLaunch`; a record that
  cannot be read is `Date.distantPast`), for the process after a process death: a
  `ContinuousClock` instant means nothing once the process or the device restarts. The default
  store is in memory and dies with the process; the app backs it with a file in its Application
  Support (`FileAppLockBackgroundStore`, excluded from backups). Android keeps no such record: its
  new process opens on the login screen. The timeout is read from the
  Keychain, which can fail, where Android's preferences cannot; a read that fails counts as a
  timeout of 0, so the observer locks at once, failing closed. Android's `EngagedCallHook` can hold
  the close back while a call is engaged; the app has no calls, so the close always follows the
  lock at once.
- **Login screen.** The lockout and wrong-PIN lines are English, as Android writes them in
  `LogInViewModel` rather than in its strings. Android's "I understand" on the lockout modal ends
  the process (`exitProcess(0)`) and the warning's "Exit App" finishes the activity; iOS gives an
  app no way to quit itself, so the warning drops its "Exit App" button and the lockout modal's button closes it (see Exit app); the
  lockout text ends at the time, without Android's "The app will close now." (`ios_overrides.json`).
  Android's lockout countdown runs outside `launchWithErrorHandling`, so a failed lockout end or
  attempts read throws out of `viewModelScope` and ends the process, which restarts on the login
  screen; a Swift task that throws just ends, which would leave the lockout modal up for good, so
  iOS keeps the first failure in a row as `error` and retries on the next tick. While locked out
  the view model refuses the biometric prompt and a biometric success, which Android's lockout
  modal leaves out of reach, and the modal's guards (not dismissible, its title and message, its
  button exiting the app, the PIN pad hidden) are decided in `LoginModal`. Hilt gives each lock a
  new `LogInViewModel`; iOS may hand a later lock the same one, so `loginSuccess` is a one-shot
  event the screen consumes as it navigates, and one left from an earlier login is dropped as the
  screen appears, never navigated on. A PIN or Face ID check that ends after its PIN pad has gone
  (`forgetTypedPin`, as `LoginView` disappears) opens no session, and the pad's message and
  biometric prompt go with it. A pad that stays on screen while the app leaves is not gone: the
  session its check then opens is the app lock's to close (see the park below). One biometric
  prompt is up at a time, the one asked for last.
  The pad's biometric key is `PinBiometryKey`: Android draws its fingerprint for every sensor,
  iOS the Face ID or Touch ID icon under the sensor's name. A tap on it keeps the pad under the
  prompt, where Android turns to its fingerprint screen, and lets typed digits go. Only the system
  knows why it refused, so the second try after a passing refusal (`.unavailable(mayPass:)`:
  anything but a lockout, no enrolled biometric, no passcode or no permission) waits for the app
  to be active and `biometricSecondTryDelay` more, where Android waits for the keyguard, and an
  app that is away as that ends is waited for again. A prompt the system takes down itself
  (`LAError.systemCancel`, `appCancel`), as when the app is left while it is up, counts as
  cancelled, like one the person dismissed, and gets no second try. The login stays mounted
  under the call screen, whose pad has a view model of its own, so the two share `LoginPads`:
  only the pad in front raises a prompt that nobody tapped for, and never while a PIN is under
  way on either, over a modal or with the session open or parked. A pad
  that was left has that try again when the app is back; iOS raises no prompt of its own at a
  return otherwise. A refused tap says `face_id_failed_use_pin` or `biometric_failed_use_pin`,
  where Android says to unlock the phone first: no iOS app is on screen while the phone is
  locked. For the same reason the pad of a call has no locked state. A release build logs the
  refusal by the system error's type alone, a debug build adds its code. The inline error is
  `PinEntryBody`'s
  status line, in the palette's `errorText`, as on every PIN screen.
  The biometric layout shows Android's fingerprint drawable and text on every device, a Face ID
  one included, as Android shows them for every sensor; the system prompt names the sensor. The
  prompt runs through the biometrics screen's `BiometricsDevice` (see Biometric state and prompt).
- **Security warning.** Both platforms show the warning in the app's bottom window (`InfoModal`):
  one title, one message and one button. A high or critical finding is not dismissible and offers
  "Exit App" only; Android finishes the activity, while an iOS app cannot quit itself, so the
  composition root passes no exit action and `InfoModal` draws no button. Any other finding
  offers "I Understand", and a tap on the scrim or VoiceOver's escape gesture dismisses it. The
  window tells the most serious finding not accepted yet, and "I Understand" accepts that one. The
  texts for a jailbroken phone, a changed app, a developer version and a simulator are worded for
  iOS (`ios_overrides.json`). The finding of an app that did not come from the App Store, with its
  texts (`ios_additions.json`), is iOS only. A tool inside the app or a debugger is accepted for the
  run alone, the other findings are stored. A write that fails keeps the warning up, where Android
  holds the acceptance for the run. An erase clears what the run accepted, as Android's restart
  does. `AppRootView` blurs the app behind it (`AppRootView.isBlurredBehind`).
- **Download conditions.** Android's `PlatformDownloadConditions` reads the default network's
  capabilities from a default-network callback: unmetered with `NET_CAPABILITY_NOT_METERED`,
  metered otherwise, and none once the network is lost or, from API 29 on, while the system
  blocks this app's traffic on it. iOS reads the path of an `NWPathMonitor` (`NWPathMonitorSource`,
  which now also reads `isExpensive` and `isConstrained`): none while the path is unsatisfied,
  which covers a network the system withholds from the app (cellular data turned off for it, Wi-Fi
  denied to it) as Android's blocked status does; metered while the path is expensive (cellular, a
  personal hotspot) or constrained (Low Data Mode), as iOS has no metered flag; unmetered
  otherwise, a path that a connection brings up (an on-demand VPN) included. So a Wi-Fi network
  Android's user marked metered is unmetered on iOS unless Low Data Mode is on for it, and a
  cellular plan Android reads as unmetered is metered on iOS. Android reads the active network
  once at construction; iOS starts at none and in the background, and the monitor's first report,
  which comes as it starts, and the lifecycle's, on the main thread's next turn, set the two. The
  foreground is `ApplicationProcessLifecycle`'s, the socket's and the connectivity check's.
- **Foreground starts.** Android's `AppForegroundStarts` reads `ProcessLifecycleOwner`'s current
  state for `isVisible()` and adds an observer per collector of `starts`; iOS observes
  `ApplicationProcessLifecycle` once, from construction, keeps the state, and hands each reader of
  `starts` a stream that yields once at the start when the app is in the foreground already, as an
  observer added to a started `ProcessLifecycleOwner` hears `ON_START` at once.
- **Transfer store.** Android's `TransferStore.update` writes the whole row through Room's
  `@Update`, with `peer_fetch_state` and `peer_delete_state` as the writer last read them; iOS's
  writes the whole row but keeps those two columns as the row holds them in the update's own
  transaction, so a whistle delete or a fetch moved by compare-and-set meanwhile is never undone.
  Android follow-up: the same in its update.
- **Item preparer.** Android tries again on an `IOException` and fails for good on any other
  `RuntimeException`; iOS tries again on a POSIX, Cocoa file or URL loading error
  (`ItemPreparer.isIoError`) and fails for good on any other error. Android maps a
  `SecurityException` (a grant revoked) to "Source no longer available"; iOS has no such
  exception, and the sources port throws `SourceGoneError` for a grant that is gone. iOS has no
  `OutOfMemoryError` to catch. Android recycles a photo's bitmap before the encryption starts;
  iOS lets go of it, with the re-encoded bytes it zeroes, once the encryption ends
  (`ReencodeOutcome.Reencoded.close()`), so the pixels stay in memory while the photo is encrypted.
  Android's video probe runs in `withContext`, which throws `CancellationException` for a
  cancelled pass whatever the probe read; iOS's `VideoTranscoder.probe` throws nothing, and
  `AVFoundationVideoTranscoder` answers a load the cancellation broke off as refused, so the
  preparer checks the pass and the session before it reads the probe's answer: a pass the app
  lock or a cancel stopped meanwhile stops the item, as on Android, and so does a session that
  ended meanwhile, which Android's refusal would fail.
- **Automatic downloads.** Android runs the downloads in the socket's scope and collects the
  conditions with `collectLatest`; iOS runs them in tasks of `AutoDownloads`' own, which its
  release cancels, and ends one round before the next starts, as `collectLatest` does. The day's
  counts read their numbers with `AndroidText.parseLong` and `parseInt` (NyxProtocol), as Kotlin's
  `toLong()` and `toInt()` read them; on both, a number they refuse starts the day again. The
  race of Android's `next()` is kept: a download that ends
  stopped sets its row back to `REMOTE` before it is added to the items left to a tap, so a
  concurrent decision can take the item once more, count it, and then fail to claim it while it is
  still running, which leaves it `DOWNLOADING` until the next PIN resumes it. Android follow-up:
  record the item as left to a tap before the row moves.
- **Attachment repositories.** Android's `OutgoingAttachmentRepositoryImpl` asks the providers and
  takes a voice draft on its IO dispatcher; iOS's asks them in its nonisolated async members, off
  the caller's actor, as the picked sources port is synchronous. Android zeroes the key array it
  handed the row; iOS takes the draft's key as a `SecretBytes` copy (`VoiceDraft.Taken`), copies it
  into the row's `Data`, and wipes both however the transaction ends, the `Data` with the limits of
  `Data.wipe()`. `IncomingAttachmentRepositoryImpl` builds the whistle blob deletes it wakes on
  first use and keeps them for every later report, as Dagger's `Lazy` does, and a failure to build
  them reaches the caller after the report's rows are written and keeps nothing, so the next
  fetched item builds them again, where Dagger's `get()` cannot fail. `WhistleAttachmentsRepositoryImpl` is a struct: it holds nothing that changes.
- **Observed values.** `StateCell`, which stands in for a `MutableStateFlow`, yields to its
  readers outside the lock that guards its value, under a second lock that keeps the yields in the
  order the values were set. A yield under the value's lock deadlocked against a reader being
  cancelled: the cancel holds the reader's task lock while its stream's termination handler takes
  the value's lock, and the yield holds the value's lock while it takes the reader's task lock to
  resume it. `AppForegroundStarts` yields the same way. Android's `StateFlow` has no such lock to
  invert.
- **Chats start.** Android's `ChatsViewModel` loads in `init`; iOS loads as the tab first appears
  (`onAppear()`), and building the view model reads nothing (see Screen start). The conversations
  are marked loading as the tab appears, where Android marks them in its job before the first
  suspension, which `Dispatchers.Main.immediate` runs at once.
- **Chats search.** Android's people and message searches collect each search's flow inside
  `combine(...).collect { flow -> flow.collect { ... } }`, one at a time, so a search over the
  database's flow, which does not end, holds the collector, and a later query, filter or leaving
  the search is not searched until it ends: the results stay those of the first query. iOS
  cancels the running search when one of its inputs changes and starts the next, as
  `collectLatest` would. Android follow-up: `collectLatest`, or
  `flatMapLatest` before `collect`. The query's debounce, its `distinctUntilChanged` and the wait
  of `combine` for every input's first value are kept: nothing filters or searches until the
  first query has stood for 300 ms.
- **Chats search text matching.** Android's `MessageDao.searchMessages` and
  `ConversationDao.searchConversations` use SQLite's `LIKE`, which reads `%` and `_` in the query
  as wildcards (a search for "100%" finds "1005") and folds the case of ASCII letters only (a
  search for "šta" never finds "Šta"). iOS's `MessageStore.searchMessages` and
  `ConversationStore.searchConversations` call `nyx_contains(text, query)`
  (`DatabaseFunction.nyxContains`, registered on every connection), which is
  `KotlinText.containsIgnoringCase`, the match the people search already uses: each character of
  the query stands for itself and a letter matches its other case in any script
  (`MessageStoreTests`, `ConversationStoreTests`, `ChatsSearchIntegrationTests`). Android
  follow-up: escape `%`, `_` and `\` with `ESCAPE` and compare lowered text. `ContactStore`'s
  contact search, which the group picker uses and not this tab, keeps `LIKE`.
- **New chat sheet.** Both tabs' "+" opens the same sheet of four rows, "New chat", "New group",
  "New whistle" and "Note to self", as Android's does since 94015941 (`NewChatChooserSheet`,
  NyxDesignSystem; every callback is required). Both view models send the same
  `NewConversationRoute` (`NewConversationRoutes`) and the Note to self's double tap opens it once;
  Android hands the route to a `NavigationHandler`, iOS to a `.newConversation` event the screen
  routes. The new-contact route is single-top (`ScreenNavigation`), as Android's. Not single-top on
  iOS: `ScreenNavigation.openChat`. The Whistles empty state's call to action still goes straight
  to the directory. The button's description is `content_desc_new_conversation` on both tabs
  (`NewConversationChoicesTests`).
- **Bottom bar under a modal.** A sheet of a tab reaches the screen's bottom edge, where the tab
  bar is drawn above it. While a modal shows, iOS's `BottomNavigation` is invisible, not tappable
  and hidden from VoiceOver (`BottomNavigationLayoutTests`), so the sheet's last row, "New
  whistle" among them, is seen and takes the tap. Android's modal is above its bar.
- **Scanner Back.** After the scanner connects a contact, or reads an invitation that is accepted,
  and opens the chat, Android's Back returns to the scanner. iOS's `ScreenNavigation.openChat` and
  `modalOpenedChat` pop the New contact screen with `popUpTo(NEW_CONTACT) { inclusive = true }`, so
  Back goes to the list the user came from (`NavigationTests`). Android follow-up: the same
  `popUpTo`.
- **Encryption notice.** Every chat, direct, group and whistle, starts with a centred notice, a lock
  and "Messages are end-to-end encrypted. No one outside this chat, not even Nyx, can read them."
  (`chat_encryption_notice`, an iOS-only string for now), once the oldest message is in the window
  (`ChatUiState.showsEncryptionNotice`, `ChatRow.encryptionNotice`). It is a row of the list, not
  a message, and is never stored. Android's `SystemMessageItem` draws such a notice only for a
  stored `SYSTEM` message, and nothing writes one. Android follow-up: the same row, and a key of
  its own to align with this one.
- **Chats refresh.** Android's `onRefresh()` starts a second collector of each stream beside the
  first; iOS cancels the first and starts a new one, so a refresh leaves one collector of each.
- **Chats contact tap.** Android's `onContactClicked` starts a new lookup of the contact's
  conversation on every tap, so a double tap on a recent contact or a person the search found
  navigates to the chat twice. iOS sets `isOpeningContact` as the tap lands, before the lookup's
  job starts, ignores every tap on a contact while it is set, and clears it when the lookup ends,
  whether it found the chat, found none, failed or was cancelled; a tap after that looks up
  again (`ChatsViewModelPortTests`). Android follow-up: the same in-flight guard on
  `onContactClicked`.
- **Chats profile cancellation.** Android's profile load catches every `Exception`, a
  `CancellationException` too, and falls back to "User"; iOS lets a cancellation end the job, and
  the name is never drawn on either.
- **Chats logs.** Android logs a failed mute or delete with the use case's message; iOS logs the
  failure alone, as the message can carry the store's text. A stream that fails is logged by its
  error's type and sanitized message, as everywhere (see Logging).
- **Chats layout.** Android draws the tab edge to edge and pads its header 20 points (10 over a
  list) from the top of the screen; iOS measures the same padding from the screen's edge
  (`EdgeToEdge.spacing`), so under a status bar taller than the padding the header sits at the
  safe area's top. The search bar sits at the safe area's top, where Android's sits at the
  screen's. The list's and the "+" button's bottom padding, `bottomContentPadding` plus 20 and 30
  points, is measured from the bottom safe area, as Settings measures it (see Settings content
  padding). Android blurs the tab behind each of its sheets with Haze, the "+" button included;
  iOS blurs the tab's content and the button with `ModalBlur` while one shows, and draws the
  sheets over the tab. The empty state's icon and the "+" button's are Android's vector drawables,
  stroked (`StrokedDrawable`); the search and the chooser's icons are SF Symbols (see Icons). A
  recent contact's avatar takes a tap and a long press with a haptic tap, as on Android, and
  VoiceOver offers the long press as "More options", as on a chat row.
- **Create group.** Android's `CreateGroupModal` disables Create while the group is being created,
  but its keyboard's `onDone` checks the name alone, and `GlobalModalManager.createGroup()` checks
  only that the name is not blank before it sets `isLoading`. A tap on Create leaves the keyboard
  up, so Done during a slow create starts a second one, and each makes its own group. iOS's Done
  creates only when Create would take a tap (`CreateGroupModal.submitCreates`), not while
  `isLoading`. Android follow-up: check `isLoading` in `onDone`, and return early from
  `createGroup()` while one is running, as `acceptInvitation()` does. The app-wide modal host
  (`GlobalModalManager`) ports `createGroup()` with that early return.
- **Settings resume.** Android reads the security state and the notification access again on each
  resume of the screen (`repeatOnLifecycle(RESUMED)`). iOS reads them each time the tab appears
  and when the app comes back from the background while the tab is on screen
  (`SettingsResumeTracker`), as after a trip to the Settings app, but not when the scene is only
  inactive and active again, as around a Face ID prompt, where the read would race the write of
  the switch the prompt has just allowed. The view model loads as the screen first appears
  (`onAppear()`), where Android loads in `init` (see Screen start).
- **Settings system pages.** Android opens the app's notification settings
  (`ACTION_APP_NOTIFICATION_SETTINGS`) and the full-screen call setting
  (`ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT`), each falling back to the app's details screen.
  iOS opens the app's notification page in the Settings app
  (`UIApplication.openNotificationSettingsURLString`), falling back to the app's page
  (`openSettingsURLString`). iOS has no full-screen intent permission, so the access never reads
  as blocked and the full-screen row does not show; its event opens the app's page. A page that
  does not open says so on the row, as on Android. The biometric enrolment opens the app's page
  too (see Biometric state and prompt), where Android falls back from `ACTION_BIOMETRIC_ENROLL` to
  the security settings.
- **Settings biometric prompt.** Android's prompt counts `ERROR_USER_CANCELED` and
  `ERROR_NEGATIVE_BUTTON` as a cancellation, which says nothing, and every other error as a
  failure, which the row reports. iOS counts what `BiometricPromptOutcome` marks as a
  cancellation, which takes in LocalAuthentication's `appCancel`, `systemCancel` and
  `userFallback` beside `userCancel`, so a prompt the system closes, as when the app leaves the
  screen, leaves the row as it was, where Android's `ERROR_CANCELED` is a failure. The prompt's
  reason and cancel button are the onboarding prompt's (`biometrics_prompt_subtitle`,
  `biometrics_prompt_cancel`). Android's view model sends `RequestBiometricAuthentication` on
  every tap of the switch. iOS marks a prompt pending from the event until its outcome (success,
  cancellation or failure) comes back and ignores taps on the switch meanwhile, as the screen
  takes one event at a time and would raise a second prompt after the first; a resume of the tab
  also lets go of it, so an event that reached no screen cannot leave the switch dead. Turning biometrics
  off removes the key block and turns the preference off even when the removal fails, which is
  logged by its type, and a PIN login whose enrolment fails turns it off and goes on, as Android
  ignores the result of both (`SettingsViewModelTests.removalFailureStillTurnsBiometricsOff`,
  `LogInViewModelTests.failedEnrolTurnsBiometricsOffAndGoesOn`).
- **Settings saved state.** Android keeps a rename in progress in the view model's
  `SavedStateHandle`, which outlives the process. iOS keeps it in `SettingsSavedState`, an object
  the view model takes, which the app shell (`AppShell`) holds across the view models it builds, so the
  rename outlives the screen being rebuilt but not the process. A rotation keeps the view model on iOS.
- **Settings announcements.** Android's profile card is a polite live region, which reads the new
  name after a save and the reason a rename is refused. iOS posts a low-priority VoiceOver
  announcement (NyxDesignSystem's `PoliteAnnouncement`, the banners') of the name on `displayNameSaved` and of the reason as it
  shows.
- **Settings modals.** Android blurs the screen behind each of the tab's three modals, the lock
  timeout sheet, the language list and the "no biometrics enrolled" prompt, with Haze; iOS blurs
  the tab's content with `ModalBlur` while any shows (`SettingsUiState.isAnyModalVisible`). The
  sheets and the enrolment prompt are drawn over the tab, and `onModalStateChanged` tells the app
  shell, as Android's `MainScreen` hears it, so the shell can cover the tab bar.
- **Settings switch.** The toggle rows draw Material 3's `Switch` to its tokens (`MaterialSwitch`:
  a 52 by 32 point track with a 2 point outline, a 16 point thumb off and 24 on, the standard fast
  spatial spring, and the disabled colours composited over the surface, as `SwitchDefaults` does),
  not the system's `Toggle`. The switch is hidden from VoiceOver and the row is the control: the
  toggle trait, its state description as the value and its `onClickLabel` as the hint.
- **Settings content padding.** Android draws edge to edge, so its column ends
  `bottomContentPadding`, the bottom bar's height, plus 20 points above the screen's bottom edge.
  On iOS the scroll view adds the bottom safe area under the same padding, so the last row sits
  the home indicator's inset higher when the app shell passes the bar's height alone. The title
  sits 24 points below the status bar on both.
- **Settings version.** `BuildConfig.VERSION_NAME` and `VERSION_CODE` are the bundle's
  `CFBundleShortVersionString` and `CFBundleVersion`; a build number that is not a whole number
  reads as 0, as `settings_about_version_value` takes an integer.
- **Settings copy.** Android's texts that are untrue on iOS are worded for iOS in
  `scripts/l10n/ios_overrides.json`, in all 13 languages (see Strings), and `PlatformWordingTests`
  pins the wording in the built bundle and that no string of any language names Android or a
  Google service. The background delivery text names Apple's push service where Android names
  Google's, speaks of messages alone, as iOS has no calls, and names the two texts a wake alert shows, "New message" for a chat or a whistle and "New
  connection" (its first two arguments; Android's third is the call text, which iOS never shows,
  listed under `drops`); it says nothing of where the Nyx server runs. Unavailable background delivery says
  this version of Nyx lacks it, where Android says the phone needs Google Play services. The
  notification row says to allow notifications in iOS Settings, not Android settings, and the
  language row says Nyx applies a new language at once, where Android restarts (see Language
  pick). `settings_privacy_allow_full_screen_description` says the call's screen is up to iOS and
  points to no setting, as iOS has none for it; its row never shows on iOS (see Settings system
  pages). The biometric row's fingerprint or face is true of
  Touch ID and Face ID and stays as on Android.
- **Other Android wording.** The same file words the other imported texts that name something
  Android has and iOS has not: `clear_app_data_message` (delete Nyx and install it again, where
  Android clears the data under Apps in its system settings), `login_touch_fingerprint_instruction`
  (the icon at the bottom starts Face ID or Touch ID, where Android names its fingerprint sensor;
  the button above it is Use PIN instead, so the text names no button, `LogInStringsTests`),
  `modal_account_locked_message` (no "The app will close now.", as an iOS app cannot quit itself;
  see Exit app) and the integrity warning's `security_msg_phone_rooted`,
  `security_title_phone_rooted` and `security_msg_phone_blocked`, which say a phone is jailbroken
  where Android says rooted.
- **Settings load.** Android's `load()` ends at a read that throws: the error is kept without a
  banner and the spinner stays up, with no retry. iOS does the same, pinned by `should keep the
  spinner up when a read throws, as Android does`; only a missing profile takes the error path
  with its retry button.
- **QR camera.** Android previews with CameraX and reads codes with ML Kit's barcode scanner, every
  format, taking the text, URL and unknown kinds, from frames its analyser closes after use. iOS
  reads with an `AVCaptureSession` whose `AVCaptureMetadataOutput` reads QR codes only and hands
  on their text (`AVQrCodeCamera`); the session has no video data or photo output, so no frame
  reaches the app. A blank code is dropped on both. The input is the back wide-angle camera,
  Android's `DEFAULT_BACK_CAMERA`, or the default video device when there is none; the session is
  set up, started and stopped on a queue of its own.
- **QR camera lifecycle.** Android binds the camera to the screen's lifecycle, so it stops when the
  app goes to the background, and keeps it running under the invite modals, whose pause only marks
  the view model. iOS runs it only while the preview is on screen, the scene is active, the app is
  not locked and no modal is up (`QrCameraController`), so the camera is off behind a modal and
  the lock screen, and a code it read there goes nowhere; an inactive scene (the app switcher, a
  system alert) stops it too. The view model's pause and resume follow the modals as on Android.
- **QR camera permission.** Both platforms ask for the camera as the preview first shows, after the
  user taps "Allow Camera" or once the camera is allowed, and read the permission again when the
  system answers. Android's system dialog comes back on a later visit until the user refuses it
  twice; iOS asks once, so a user who refused sees an empty preview on every later visit until they
  allow the camera in Settings, which no Nyx string says yet.
- **QR scan logs.** Android's debug lines write the server DID and my pairwise DID, and its error
  line has an emoji; iOS's say which step ran or failed with neither, and name a failure by its type
  only.
- **QR code re-scanned during the flow.** Android guards the code being processed only until it is
  parsed (`isProcessingCode` goes false before the pairwise DID and the AUTH), so the same code
  still in view after the 3-second cooldown starts a second flow during a slow AUTH: a second DID,
  AUTH and modal request (an Android follow-up). iOS keeps the guard for that code until its flow
  ends, with the invite modal asked for, an error or a cancel; "Processing..." still goes as on
  Android, and a different code after the cooldown starts its own flow, as on Android. Pinned by
  `the same code re-scanned after the cooldown during a slow AUTH starts no second flow` and `a
  different code after the cooldown during a slow AUTH starts its flow, as on Android`.
- **QR invite modal under the lock.** Android's app lock navigates away from the New Contact
  screen, so an invite modal the scan flow asks for shows only once the app is unlocked. iOS's lock
  screen covers the tab, which stays mounted, so the tab holds the request while the app is locked
  and hands it to the app's modals once it unlocks, if it still stands (`InviteModalRequest`,
  `QrScanSectionTests`).
- **QR flow cancelled.** Android's `catch (e: Exception)` in `parseQrCodeAndStartFlow` also catches
  a `CancellationException` from the AUTH or the profile read before the invite modal: it shows
  "Failed to parse QR code" and leaves `isSendingAuth` or `isSendingInvite` set. iOS ends the flow
  quietly and puts both down again on every exit, pinned by `a cancelled AUTH ends the flow with no
  error and no modal` and `a cancelled profile read before the invite modal leaves no invite in
  flight`.
- **QR generation cancelled.** Android's catch of every `Throwable` in `generateDidAndQrCode` shows
  "Unexpected error" for a cancelled generation too; iOS clears the loading flags and shows nothing,
  as the tab is gone.
- **New Contact header.** Android draws edge to edge with no inset on this screen, so its header
  starts at the screen's top edge, under the status bar; iOS lays it out inside the safe area,
  below the status bar. Start keeps Android's 100 points from the screen's bottom edge
  (`EdgeToEdge`).
- **Invitation modals.** Android blurs the screen behind the two invitation modals with Haze when
  its caller passes a `HazeState`; iOS's modals draw no blur of their own, and the modal host
  (`MainNavigationView`, `MainTabView`) blurs the screens behind a modal. VoiceOver's escape gesture stands for Android's back press: it ignores a group
  invitation at any time and a connection invitation unless its accept is running.
- **Transfer jobs.** Android schedules a user-initiated data transfer job per direction on API 34
  and later, and one unique expedited work below, and prepares in a foreground service. iOS
  schedules on the BackgroundTasks framework, each API behind a small protocol of
  `TransferPlatform.swift`. On iOS 26 and later the upload, and the download the user tapped, are
  each a `BGContinuedProcessingTask` under a fixed identifier, submitted with the `.queue` strategy
  so a busy system queues it rather than refusing it; a submission outside the foreground fails,
  which is `ScheduleResult.notAllowed`, as a refused job is. A retry, or a continued task the system
  ends, waits out its back-off as a `BGProcessingTask` of its own direction
  (`com.nyx.nyxchat.transfer.retry.upload`, `com.nyx.nyxchat.transfer.retry.download`), since a
  continued task starts only from the foreground; that task runs its direction's phase only, as
  Android re-runs the same single-direction job, so no processing task prepares or transcodes on iOS
  26 and later (a queued work left from iOS 25 runs the upload and the download only). Each
  direction keeps its own back-off, as each Android job does, and any run of it, the continued task
  or its retry, that ends other than with a retry starts it again from 30 s and takes the pending
  retry back. Below iOS 26, one run of `TransferWorker` prepares, uploads and downloads in this
  process in background task time (`UIApplication.beginBackgroundTask`), and the queued work, a
  `BGProcessingTask` that needs a network, runs what is left: a transient failure waits 30 s,
  doubled for each retry in a row up to 5 h, as WorkManager's exponential back-off, and a run the
  system ends asks for the queued work at once. The system runs a processing task only while the
  device is idle, never while the user is in the app, where Android runs a job's retry within its
  back-off; so every retry, and every run the system ends, also arms the reschedule at the next
  connection or foregrounding (`TransferManager.rescheduleLater()`). The preparation
  (`PrepareService`) is background task time shared by its passes, which the last one ends, and a
  start the system gives no time is a refused foreground start, which arms that reschedule, as a
  preparation pass that still ends `retry` after the service's own reruns does
  (`PrepareService.rescheduleLater()`). That time runs out soon after the
  app leaves the foreground, where Android's `onTimeout` comes only at a foreground service's daily
  limit: the expiry stops the preparation's own passes, not the upload's or the download's, which
  hold their continued tasks' time, and arms the reschedule, where Android's `onTimeout` stops every
  pass of the runner. Background task time has no type, so a transcode runs under the same grant as
  any other preparation.
- **Transfer notifications.** Android posts a notification per job, in its channel, under a fixed
  title per phase, with an indeterminate progress. iOS shows the fixed title of each phase as a
  continued task's title, with no subtitle, and nothing otherwise: a processing task and
  background task time show nothing. A continued task must report its progress, and the system
  expires one that appears stalled, so its progress is the share of the bytes its run moved of
  the items the run reached (`TransferProgress`), in units of no size, advanced as the uploader
  and the downloader store each chunk; the share falls back when the run reaches another item.
  An upload task's pass that waits for a transcode under `PrepareService` (up to
  `TransferRunner.preparationWait`, 10 minutes) moves no byte, so the wait ticks the progress
  every 5 s by 2 units within a first slice of 600 units that a run's waits share, shown as the
  waited units plus the bytes' share of the rest; Android's notification is indeterminate and
  needs none. Once the slice is spent, after 25 minutes of waiting in one run, the ticks show the
  same units again.
  No title, subtitle, progress or task carries a name, a file name, a size or content.
- **Whistle drafts.** Android's start form takes the organisation id from its `SavedStateHandle`
  and keeps the draft out of it, as the handle's bundle is written to disk outside SQLCipher.
  iOS's whistle view models take the organisation id as an argument and keep no saved state, so
  the draft is held by the form's state alone and goes with it, as Android's does when its
  process dies. `should keep the draft out of saved state` checks that no other stored property
  of the view model holds it.
- **Whistle keyboards.** Android wraps the directory search and the first message in
  `NoPersonalizedLearning`, which asks the keyboard not to learn what is typed. iOS has no such
  request for a plain text field, so both fields only turn autocorrection off, as Android's do;
  the search does not capitalise and the message capitalises sentences, as on Android. The same
  goes for the in-conversation search's field (see In-conversation search).
- **Directory revalidation.** Android's directory view model collects the state flow inside
  `init`, which hands over its current value before `refresh` starts, so a revalidation that fails
  lands after the cached list and stays on it as the offline banner. iOS's stream delivers its
  current value a hop later, so the view model starts the revalidation once that value is in; one
  started beside it could fail first and have its banner cleared by the cached list arriving
  after it. The refresh indicator is up from the first frame on both, over the loading spinner
  and then over the cached list.
- **Directory stream failures.** Android's three directory view models catch a failing directory
  flow with `Directory stream failed` and the generic error. `ObserveOrgDirectoryUseCase` returns
  an `AsyncStream`, which cannot fail, so the branch has no counterpart.
- **Whistle headers.** Android draws the directory's, the detail's and the form's headers at the
  top of the screen, under the status bar, with their padding measured from the screen's edge.
  iOS measures the same padding from the screen's edge (`EdgeToEdge.spacing`), so the header sits
  just under the status bar wherever the inset is the larger, and hides the navigation bar, as
  each screen draws its own back button; VoiceOver's escape gesture goes back as the button does.
- **Directory pull to refresh.** Android's `PullToRefreshBox` shows its indicator while
  `isRefreshing` is true. iOS's `.refreshable` holds its spinner until the forced refresh it
  started has landed (`OrgDirectoryViewModel.pulledToRefresh()`); every body but the first
  spinner scrolls, so the pull reaches the error, the empty and the no-match states too. While
  `isRefreshing` is true and the pull's spinner is not up, as for the header's refresh button,
  either Retry and the revalidation as the screen opens, iOS draws Material's indicator over the
  body (`DirectoryRefreshIndicator`), settled where Android's settles, with the system's regular
  spinner in its circle; it shows and goes without Android's slide. It says "Loading
  organisations…" politely as it shows, which Android's indicator does not, so a refresh started
  from VoiceOver is heard to have started.
- **Language names.** Android names a language with `Locale.forLanguageTag(tag)
  .getDisplayLanguage(locale)`; iOS with `Locale.localizedString(forLanguageCode:)` of the tag's
  primary subtag, read as `forLanguageTag` reads it (two to eight ASCII letters, `und` naming
  none). The names come from each platform's own locale data, so a few can differ; a tag with no
  name shows as itself in upper case and the first letter is capitalised in the reader's locale,
  as on Android.
- **Verification dates.** Android writes the day with
  `DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)`; iOS with `DateFormatter`'s medium date
  style in the Gregorian calendar, in UTC (`formatVerificationDate`), from the device's CLDR data:
  "Aug 23, 2026" in American English and "23.08.2026" in German on both. The dates are read by a
  port of `ISO_OFFSET_DATE_TIME` and `ISO_LOCAL_DATE` (`ISOTimestamp`), strict as `java.time` is.
- **Whistle links.** Android opens a confirmed directory link with `LocalUriHandler.openUri` and
  logs a failure with its throwable. iOS hands it to the `openURL` the screen is given,
  `UIApplication.open(_:)` by default, and only when it is an https URL (`ExternalLinkOpener`),
  beside the view model's own https check; a link that does not open logs `Could not open link`
  without the link or the error.
- **Whistle announcements.** Android marks the form's validation and send failure as assertive
  live regions and the inactive organisation's explanation and the directory banner as polite
  ones. iOS posts each text as a VoiceOver announcement when it shows or changes, at high priority
  for the assertive ones (NyxDesignSystem's `liveRegion(_:_:)`, which the camera shares) and through `PoliteAnnouncement` for the banner.
  iOS also speaks the directory's refresh indicator as it shows (see Directory pull to refresh).
- **Whistle modals.** Android hands the tab's menu and delete confirmation its Haze state, which
  blurs the tab behind them; iOS blurs the tab's content with `ModalBlur` while either shows. The
  link and close confirmations are `BottomDialog`s, as Android's are full-screen dialogs with a
  panel at the bottom, bordered in `onSurface` at the whistles' border alpha.
- **Whistle logs.** The lines are Android's. The tab's `Failed to update mute state` and `Failed
  to delete whistle conversation` leave out the use case's message, which can name the
  conversation, and `Failed to load whistles` carries the error through `NyxLog`'s redaction.
- **Whistles first load.** As on Android, the tab shows loading, never the empty state, until the
  first load answers: the loading flag changes with the list it belongs to, and a blank query
  passes the search's pause at once, so the first list is not held back for 300 ms. The directory
  passes a blank query at once as well.
- **Whistle debug actions, links and chips.** Android's debug "send a file" action is gone from
  both platforms (iOS had its `DebugComposerActions` and `ChatViewModel.sendDebugFile`). Android's
  domain-only link card in a whistle thread (`dc43960`) is ported (see Link previews). The chat row's `WhistleStatusChip` sits
  under the time, as on Android, and a fetched attachment of a source's own says nothing (the
  strings `attachment_state_received_by_organisation` and `RECEIVED_BY_ORGANISATION` are gone).
- **Chat keyboard.** Android keeps the composer above the keyboard with `imePadding()` and pads
  the list by the composer's measured height, footers included. iOS puts the composer in the
  list's bottom safe-area inset (`safeAreaInset(edge: .bottom)`), which the keyboard and the
  composer's own height move, and the list scrolls the keyboard away interactively. A whistle's
  field wraps in `NoPersonalizedLearning` on Android (`IME_FLAG_NO_PERSONALIZED_LEARNING`, with
  autocorrect off); iOS has no request that keeps the text out of the keyboard's learning, so a
  whistle's field turns autocorrection off (`autocorrectionDisabled`), the one hint it has. The
  keyboard is put away when the composer leaves the screen or the camera opens. Send leaves the
  keyboard up on both platforms, so a second message follows without raising it again
  (`abb2d93`).
- **Chat scrolling.** Android draws the rows newest first in a `LazyColumn` with
  `reverseLayout = true`, so index 0 is the bottom. iOS keeps `buildChatRows`' newest-first order
  for the logic and draws the rows reversed in a `LazyVStack` anchored at the bottom
  (`defaultScrollAnchor(.bottom)`). "Already at the bottom" (`FOLLOW_LATEST_ANCHOR_INDEX`) is read
  from the rows on screen, which `ChatRowTracker` follows by each row's frame in the list's
  coordinate space, where Android reads `firstVisibleItemIndex` (`ChatListScrolling.followsLatest`). A search result scrolls its row into
  view and highlights it for the same 1.5 seconds. Navigation Compose disposes the chat under a
  pushed screen, so on the way back Android scrolls to the search result and highlights it again.
  iOS keeps the chat, its scroll position and the target it handled under the pushed screen; the
  target the screen hands the view model again as it re-appears is dropped as one already handled,
  as is one whose highlight a push cut short, and the list follows new messages again
  (`ChatListScrolling.targetAction`). Android's handled-target check also comes before its miss
  check, so a message deleted while it is highlighted leaves its target set and the list stops
  following; iOS drops that target too.
- **Chat window.** Android's chat holds the newest 200 messages (`WINDOW_PAGE`), asks for a page
  more when the 30th row from the oldest comes on screen (`LOAD_OLDER_THRESHOLD`), and goes back to
  200 at the newest message unless a page is loading, a jump is running or a scroll target is
  waiting. iOS keeps those numbers and the rules, in `ChatViewModel` (`windowLimit`, `loadOlder()`,
  `onAtLatest()`, `jumpToMessage(_:)`) and `ChatListWindowing`, but not the way they are built:
  - The window size is `ChatViewModel`'s, and each size is its own stream, a `StoreObservation` of
    `MessageStore.getMessagesWithAttachmentsForConversationWindow(_:limit:)`, which the view model
    cancels and starts again when the size changes, where Android collects a `Flow<Int>` of the
    limit through `flatMapLatest`. The repository asks the store for `limit + 1` rows and says
    whether one more came (`MessageWindow.hasOlder`), so the view model never counts the history.
    The first read shows the loading state; a size change keeps the list and its messages on
    screen until the larger window arrives, and a stream that ends in an error clears the wait.
  - A jump (`jumpToMessage(_:)`, the scroll target of a search result or a quote) asks the
    repository for the message's position (`positionOf`), grows the window to
    `ceil((position + 1 + 30) / 200) * 200` rows (`JUMP_CONTEXT`), waits for that window
    (`WindowArrival`) for five seconds (`JUMP_TIMEOUT`, on the injected clock), and only then sets
    `scrollToMessageId`. A second jump supersedes the first (a ticket), and a message that is not
    there leaves the list alone. The top of the list shows a linear bar while a jump runs and a
    spinner while a page loads, drawn over the list; Android's spinner is a row of the list.
  - Opening a chat marks the whole conversation read when `hasOlder` and its unread count is
    higher than the unread messages the window shows (`MarkMessagesAsReadParams.wholeConversation`
    to `markConversationAsRead`), which reaches the messages from others only, so ours keep their
    status.
  - An older page lands above the rows on screen, and a bottom-anchored `ScrollView` does not keep
    its place when rows are added above it (Compose's `reverseLayout` does). `ChatRowViewport` holds
    the oldest row on screen when the oldest row held changes: it reads that row's frame and the
    top of the content (the scroll offset) before the data changes and, after a short settle, puts
    the row back where it was, moved by what the user scrolled meanwhile, with
    `ScrollViewProxy.scrollTo`
    and an anchor point worked out for that top (`ChatListWindowing.anchorPoint`), so the row
    keeps its place to the point and is not snapped to the top edge. It does so for a page the
    user scrolled to and for the oldest row dropped from a full window; it leaves the row alone
    when the scroll view has kept it, which it does for a dropped row, and when the user stands at
    the newest message. A window grown for a jump (`isJumping`) is not held, and a scroll asked
    for through `ChatScrollHandle.scrollTo` cuts a restore short, so the jump's own scroll is
    never undone. What is on screen is not looked at while a restore runs, so rows that have
    just landed at the top do not ask for another page; the look comes once it is done.
    `ChatRowViewportTests` and `ChatRowTrackerTests` show each on a hosted `ScrollView`. A message
    that arrives at the newest end moves nothing. Not run on a device: a fling still running when
    the settle ends is stopped by the scroll, where Compose keeps it, and the old rows show
    displaced for the settle's 60 ms. `.scrollPosition(id:)` was tried first and does not keep a
    row when rows are added above it in a `LazyVStack`.
  - The jump-to-newest button (`JumpToLatestButton`, 44 pt, `composerGlass`, the `arrowDownward` icon at 24 pt) scales in from nothing at its own centre with a fade (`JumpToLatestButton.transition`), never sliding, and its badge hangs over its top edge without widening its box; it shows past two rows
    from the newest (`isAwayFromLatest`) with the count of arrivals while away (`ArrivalTally`,
    on `countArrivals`), and a tap scrolls to the newest message and counts again from zero.
  - Message and composer text are 14.5 sp (`NyxTypography.chatTextSize`, Inter Light in the
    composer, `chatMessageBody` 14.5/19 in the bubble), as `1d8e928` sets them. Both come from
    `Type.kt` through `scripts/tokens/gen_tokens.py`, which reads a top-level `val Name = N.sp` as
    a named size that a text style may reference by name (`TokenParityTests`).
  - The queries the all-history chat used (`getMessagesWithAttachmentsForConversation` and the
    paged and counting ones) are gone, as nothing reads them. The search reads the stored history
    in pages of its own (see In-conversation search). A quote of an original older than the
    window jumps to it, and a deleted original is not tappable (see Swipe to reply).
  - The 51c9826 log lines of a voice note or an attachment send that stopped carry the kind of
    error, its field and the refusal, and never a value (`ChatViewModelWindowTests`).
- **Chat context menus.** iOS adds none: a long press on a bubble, an attachment tile included,
  selects the message. The debug-only composer action is a SwiftUI `Menu` over
  the system's file importer where Android draws a `DropdownMenu` over `GetContent`; it has not
  been run on a device.
- **In-conversation search.** The search is Android's (`eeee227`): the menu's Search row replaces
  the header with a query field and the composer with the position among the matches and the
  older and newer arrows, the matches are marked in the bubbles, and the list is parked on the
  current one. These differ.
  - Matching is `ChatSearch`, which folds case and diacritics, the stroked letters and nothing
    else as `ChatSearch.kt` does, one code point at a time and by UTF-16 code unit, so the ranges
    it marks are the offsets Android's `String` has (`ChatSearchTests`). Case is folded with
    `KotlinText.lowercaseChar`, Java's simple mapping, rather than Swift's `lowercased()`. A
    bubble turns the ranges into `AttributedString` runs (`MessageBodyText.marked`), counting the
    Unicode scalars a UTF-16 offset passes. As on Android, `matches` is the
    rule stated for the tests alone: the view model scans with `findMatchingIds` and the bubbles
    mark with `matchRanges`.
  - The scan reads `MessageStore.getSearchablePage`, a keyset page of 2000 rows ordered by
    `(timestamp, id)` over `index_messages_conversation_id_timestamp_id`, which `EXPLAIN QUERY PLAN`
    shows without a temporary sort (`MessageStoreWindowTests`). It runs in a `@concurrent` function,
    off the main actor, as Android's runs on `searchDispatcher`, and the pause for typing
    (250 ms) is a sleep on the view model's injected clock, which `TestClock` moves, where
    Android's tests move `testDispatcher.scheduler`. The scan follows what a query can match: the
    window's ids and texts, not a status or a transfer's progress (`searchSignature`). A refresh of
    the scan, which a new message or the window the jump to an older match grows starts, keeps the
    match the reader is on when it lands, not the one it was on when it began, so an older or
    newer tap made meanwhile stays (`ChatViewModelSearchTests`). Android keeps the match captured
    at the start.
  - Each landing on a match is a repeatable jump (`jumpToMessage(_:repeatable:)`), as a tap on a
    quote is: the list scrolls to it and marks it, also when it is the message the list is on.
    The window is not trimmed back to 200 while a search is open, and the jump-to-newest button
    and the follow of a new message are off.
  - The marks are `highlight` of the palette at 0.4 for a match, at 0.75 with dark letters on
    our own bubble, and solid with dark letters for the current one. The current match also reads
    "Current search match" to VoiceOver, as the value of its row (`currentMatchSemantics`, an
    `accessibilityValue` that is empty for the other rows, so a row keeps its identity as the match
    moves and its state with it), and the position text is spoken politely when it changes
    (`PoliteAnnouncement`).
  - Android wraps the field in `NoPersonalizedLearning`, which asks the keyboard not to learn what
    is typed. iOS has no such request for a plain text field, so the field turns autocorrection off
    and nothing more (see Whistle keyboards). A link and a match share one `AttributedString`
    (`MessageBodyText.marked`), so a match inside a link keeps both (`ChatLinksTests`).
  - Android's `BackHandler` leaves the search before it leaves the chat. iOS has no system back: the
    arrow in the search header leaves the search, and the edge swipe leaves the chat as it does
    anywhere else.
  - The up arrow is `MaterialIcon.keyboardArrowUp`, an SF Symbol (`chevron.up`).
- **Swipe to reply.** The reply, its quote and its bar are Android's (`863b0b0`, `f5a0cfa` and the
  quote parts of the window commits); these differ.
  - Android's `swipeToReply` is a pointer loop that waits for the touch slop and then consumes the
    drag. iOS feeds the same state into `SwipeToReplyDrag` from a `DragGesture` with an 8-point
    minimum distance in a simultaneous gesture, so the list's vertical scroll and the row's
    children keep their own touches; a touch that starts more up and down than across belongs to
    the scroll for good, and the move that crosses the slop moves nothing, as on Android. The
    tick is `sensoryFeedback(.impact)`; the arrow is `arrowshape.turn.up.left.fill` (Material's
    `Reply` has no SF Symbol), flipped by the layout direction as Android's auto-mirrored icon is.
    The spring that brings the content back is SwiftUI's default spring, where Android's is its
    own `spring()`. The gesture's feel on a device has not been tried: it is held by the pure
    `SwipeToReplyDrag` tests; `ReplyUITests` drove it on the simulator, and no gate runs it now.
  - The modifier is the same view whether the row can be replied to or not (the gesture's
    `including:` mask and the "Reply" action's presence change, not the view tree), so opening or
    closing the search, which turns the swipe off, does not reset the state of the visible
    bubbles (`RowIdentityTests`).
  - VoiceOver gets the "Reply" action on the row (`accessibilityActions`), as a custom
    action on a merged node on Android; a row with attachment tiles or a tappable quote keeps its
    parts focusable and puts the action on a container labelled with the time (or the sender and
    the time). A quote of a stored original is a button, as it is a click on Android; one that is
    not stored is read and does nothing.
  - `QuoteBlock`'s author line is Material's `labelMedium` at semibold, which `NyxTypography` has
    no style for, so it is defined beside the block (`QuoteBlockDefaults.authorStyle`). The bar is
    the composer's glass with a 16-point corner (`composerGlass(cornerRadius:)`, 50 by default).
  - **The reply columns and the link preview.** Room's `@Insert(REPLACE)` and `@Update` write
    every column, which is safe on Android because its entity carries `reply_quote` and
    `link_preview`. GRDB's record upsert would write them from a record mapped from the domain's
    `Message`, which a status change or a redelivery writes again, and so would erase a stored preview
    and the quote of a message written a second time. `MessageStore` therefore never
    writes `reply_to_message_id`, `reply_quote` or `link_preview` on a row that exists: the first
    write of a row (insert) sets them, a later write of the row leaves them, and
    `MessageStoreReplyColumnsTests` runs every write path against a row that has all three.
  - **Link previews.** A body's `link_preview` is read, stored and shown (see Link previews); a
    body whose only field besides the text is a malformed `link_preview` is the text as it
    arrived, as on Android.
  - **Bodies.** The codec compares and cuts by UTF-16 units and code points as Kotlin does
    (`ReplyToCodecTests`, and `ReplyToFixtureTests` over `reply_to_fixture.json`, which Android's
    code wrote). A lone surrogate cannot be a Swift `String`, so a body that carries one is read
    through the JSON port's own replacement, as the rest of the transport is
    (Transport, JSON). `JsonText` takes Java's `Character.isLetter` and `isDigit` from
    the Unicode version of the platform's `generalCategory`, which can differ from the JDK's for
    a letter added since; the guard refuses a lenient form only outside strings, and the words it
    allows there are the ASCII ones, so the difference reaches no body either side writes.
  - **Nesting.** Android's `JsonText.exceedsDepth` keeps a body nested more than 64 levels as plain
    text, and iOS does the same in `InboundMessageJson.parseWhole` and in `ReplyToCodec`, so a body
    of thousands of `[` neither overflows the stack nor reads as a reply
    (`InboundMessageJsonTests`, `ReplyToCodecTests`, `JsonTextTests`).
- **Link previews.** A text with an https link is sent with a preview the sender's phone builds
  (`0263c32`, `5ffb631`, `dc43960`); these differ.
  - **The transport.** `URLSession` cannot pin the address a name resolved to, and a URL with an
    IP literal breaks the server name and the certificate check. `NetworkLinkTransport` therefore
    opens a Network.framework `NWConnection` straight to the address `GuardedDns` vetted, with the
    host name as the TLS server name, `http/1.1` as the only protocol, a verify block that applies
    `SecPolicyCreateSSL(true, hostname)` (`trustedAnchors` replaces the system's anchors in tests
    only) and `preferNoProxies`. `LinkHTTP1` is the HTTP/1.1 client written by hand over it: one
    GET with `Accept-Encoding: identity` and `Connection: close`, a head of at most 16 KiB,
    a refusal of a `Content-Encoding` that is not identity, and the three framings of a body
    (a length, chunks, the end of the connection), a cut one being `truncated`
    (`LinkHTTP1Tests`, `FramedLinkBodyTests`, `NetworkLinkTransportTests`). The fetcher resolves
    each hop itself and hands the transport the vetted addresses (`LinkPreviewFetcherWiringTests`),
    and the transport is an injectable protocol, so no test reaches the network: the fetch is run
    against `LoopbackHTTPServer` over TLS with `TestTls`'s certificate as the only anchor
    (`LinkPreviewFetcherTests`).
  - **`LinkURL`** is the part of OkHttp's `HttpUrl` the policy and the redirects need, and it is
    stricter where a different reading would be a risk: exactly `scheme://`, a host of letters,
    digits, hyphens, dots and underscores once an internationalised name is turned into its ASCII
    form (`URLComponents.encodedHost`, whose UTS 46 mapping lower-cases, where
    `IDN.toASCII(ALLOW_UNASSIGNED)` does not), no `%` in a host, and a port outside 1 to 65 535 is refused
    (`LinkURLTests`). A relative `Location` is resolved against the URL it
    came from.
  - **Text.** The page's charset is the header's, else the meta tag's; bytes that are not valid in
    it are read as UTF-8 with replacement characters, never as a failure
    (`LinkPreviewFetcherTests`). A cut that splits a surrogate pair gives U+FFFD, since a Swift
    string holds no lone surrogate. `Character.digit`, which reads the digits of a numeric entity,
    is approximated by `HeadTagScanner.javaDigit`. `LinkDetector` reads the text's first 32 768 UTF-16 units and counts every
    offset in them (`LinkDetectorTests`).
  - **Android's pattern leaves `rtsp://example.org/a` half a link**: its documentation says an
    `rtsp://` match is left as text, but its pattern has no alternative for that scheme, so the
    host after the slashes is found as a bare domain. iOS keeps the pattern as it is, and the case
    is `another scheme is no link of its own...`.
  - **Opening and copying.** A link is a `nyx-link:<index>` URL in the text view, resolved against
    the text's own links by `LinkTag`, so the system never opens one itself; `LinkOpener.urlToOpen`
    also requires a host. In a whistle thread, and until the conversation is known, a tap asks
    first, on `BottomDialog` with the whole address and its host in bold (`LinkTapAction`,
    `LinkConfirmModal`). Android copies on a long press on the link itself; iOS offers "Copy link"
    in the context menu of a bubble that has links (one "Copy link" item for a single link, else one
    item for each link, named by its text), and VoiceOver gets a "Copy link" action on a row with exactly one (`LinkTag.onlyLink`,
    `ChatLinksTests`). The pasteboard copy always shows a toast and a tick, as iOS has no system
    confirmation.
  - **The card** is drawn from the app's tokens (`LinkPreviewDefaults`: a 120-point thumbnail, and
    a host line of Material's `labelSmall`, which the app's `Type.kt` does not override, as a system
    font at 11/16, medium), with one VoiceOver button for the whole card. The thumbnail is read through the attachment image loader keyed by the
    message id (`AttachmentImageRef.linkPreview(messageId:)`), never carried in the list. A
    whistle thread's card is the domain of its first link and loads nothing (`ChatRowsTests`).
  - **The setting** is off until the user turns it on (IB6, nyx-android 81e0209: a preview asks
    a third-party server about a link the user typed, so it is opt-in), in the same encrypted
    preferences as the
    auto-download settings, which a device wipe clears (`LinkPreviewSettingWipeTests`). The
    repository `throws`; the Settings switch shows off when the setting cannot be read, and goes
    back when its write fails (`SettingsViewModelTests`); the gate in front of the fetch treats a
    setting it cannot read as off (`BuildLinkPreviewUseCaseTests`).
  - **What is stored is what is sent.** `MessageRepositoryImpl.storeMessage` returns the message as
    it stored it, and `sendMessage` dispatches that: a whistle's message has no preview in the
    row and none in the frame, where Android's repository stores without it and sends with it, and
    leaves the rule to `SendMessageUseCase` alone (`MessageRepositoryImplLinkPreviewTests`). A
    delete of a message blanks its text and leaves its preview and thumbnail, as Android does.
- **Chat pickers.** Android picks photos and videos with the Photo Picker
  (`PickMultipleVisualMedia`) and files with the Storage Access Framework (`OpenMultipleDocuments`),
  whose `content://` URIs the classifier reads under persistable grants. iOS shows
  `PHPickerViewController`, with no photo library access, so it asks no permission as the Photo
  Picker asks none, and `UIDocumentPickerViewController`, which copies the picked files for the app.
  The photo picker picks up to `SendAttachmentsUseCase.maxItems` in pick order and offers videos
  only where a peer receives them; the view model holds at most that many from either. Neither
  hands out a URI another process can open, so
  `AttachmentPickStaging` (the composition root's, S13) keeps each pick where a send can read it and
  hands the view model its source URI. Android's picker hands its URIs back at once; staging can
  take a while (a photo still in iCloud, a long video), so a picker that closes with picks reports
  so before it stages them, and the view model marks the composer busy from then on
  (`ChatViewModel.onPicksStaging()`): the "+" spins and Send stands where the mic does until the
  staged picks are read. Each staged pick is a plaintext copy in the app's container, where an
  Android pick is a URI its provider owns, so the view model hands back to the staging
  (`AttachmentPickStaging.discard(sourceUri:)`) each pick no selection holds any more: a chip
  removed, a pick the selection did not take or could not read, a selection a voice note displaced,
  the selection left when the chat goes, and picks that arrive after it went. Without a staging the
  document picker's copies are deleted at once. The composition root's staging (`SystemPickStaging`
  over `PickedFiles`) keeps its copies in a directory of its own, excluded from backups as `tmp/` is; its source provider deletes a copy when
  the preparer gives the source back once the item is encrypted (`AttachmentSources.releaseGrant`);
  and the directory is emptied at the app lock, at every start and at a logout, as `tmp/` is, so a
  pick whose item was not yet encrypted by then finds its source gone, as a camera recording does.
  The pickers sit behind `AttachmentPicking`, so the screen's tests open none;
  `AttachmentPickerTests` (iOS-only) checks how each is configured, that its end is reported at once
  with whether it stages, that its picks are reported once, and that its copies go without a
  staging. Neither has been run on a device.
- **Chat microphone.** Android asks for `RECORD_AUDIO` again after a refusal until the user chooses
  "Don't ask again", so its reason under the composer offers "Allow microphone" first and Nyx's
  settings page after (`MicrophoneRefusal.ASK_AGAIN`, `OPEN_SETTINGS`). iOS asks once: a refusal
  is final, so every reason it shows opens Nyx's page in Settings, and a grant made there clears the
  reason when the chat comes back to the foreground (`MicrophoneGate.onScreenStarted()`). The hold
  is a drag gesture from zero distance fed to `VoiceHoldGesture`, where Android reads the pointer
  events; Android also keeps the mic out of the system's back gesture (`systemGestureExclusion`),
  where iOS's back swipe starts at the leading edge, away from the mic. The lock pill's geometry and run-down and the tab bar's selection pill follow Android's. The hold, the grant and the recording have not been run on a
  device.
- **Chat export.** Android starts a hand-off with an activity result contract over the data
  layer's intents (`ExportHandoffContracts`) and a save with SAF's `CreateDocument`
  (`SaveDocumentContract`), and hears back through the activity result: the other app returning,
  when the controller ends the hand-off, and the document the user created, which the controller
  then saves into. iOS starts both through the environment's `AttachmentExportLauncher`, which the
  composition root's `ExportLauncher` forwards to the attachment layer's `ShareSheetExport.present(_:)` and
  `DocumentPickerExport.save(attachmentId:as:)`, and awaits them. A hand-off returns once its
  share sheet is gone, ended by the launcher, so the controller does not end it again. A save
  returns what the save answered: the launcher writes the item into a document of its own and
  raises the document picker over it, since the iOS picker exports a file that exists, so the
  controller asks no save of its own; it says "Saved" for `saved`, the save's failure for
  `refused`, and nothing for no answer, a cancelled picker. "Preparing…" therefore shows from the
  tap until the picker is gone, the picker covering it meanwhile, where Android shows it after the
  picker, while the document is written, and the one-export-at-a-time rule holds over that whole
  time. Nothing takes the export when the screen has no launcher, Android's
  `ActivityNotFoundException`, and when the launcher throws on a hand-off, which it does only when
  it could not offer the copy: the controller then ends the hand-off itself and says so as Android
  does. A share sheet that cannot be shown, as over no view controller, says nothing: the
  attachment layer's presenter returns without showing it, and the hand-off ends as after a sheet
  that was. The launcher has not been run on a device.
- **Chat transient messages.** Android shows a `Toast`. iOS has none, so the screen draws the
  message over its bottom edge for two seconds (NyxDesignSystem's `Toast`, which the attachment
  viewer shares) and posts it as a polite VoiceOver announcement.
- **Chat confirmations.** Android draws the leave and remove confirmations in a `Dialog` window of
  their own, as the close-whistle confirmation is drawn, with `SecureDialogWindow` and a scrim
  that dismisses where the platform's outside tap does not. iOS draws them in the screen's own
  window, which the privacy cover covers, in NyxDesignSystem's `BottomDialog`
  (`GroupConfirmationModal`): the same scrim, which dismisses, sheet and buttons, with the scrim
  hidden from VoiceOver and the escape gesture dismissing it.
- **Chat status icon.** A product decision, not a platform difference: neither platform draws a
  delivery or read glyph. A message that is sending, sent, delivered or read draws nothing beside
  its time and says nothing to VoiceOver; only a failed message carries a mark, the error outline
  labelled "Not sent", with its reason and Retry under the bubble. A message still sending, or
  failed, keeps its dimmed bubble. The domain keeps every `MessageStatus`.
- **Member picker saved state.** Android keeps the picker's query and selection in the view
  model's `SavedStateHandle`, which outlives the process. iOS keeps them in
  `GroupMembersSavedState`, which the app shell (`AppShell`, one per entry) holds across the view models it builds for
  the picker, so they outlive the screen being rebuilt but not the process.
- **Camera.** Android previews and captures with CameraX: a `PreviewView`, `ImageCapture` for a
  photo it hands over in memory as an `ImageProxy` with its `rotationDegrees`, and `VideoCapture`
  over a `Recorder` that writes a file and reports `VideoRecordEvent`s. iOS runs an
  `AVCaptureSession` behind the `CaptureCamera` port (`AVCaptureCamera`), so the screen's tests
  touch no hardware: an `AVCaptureVideoPreviewLayer`, an `AVCapturePhotoOutput` asked for a JPEG,
  whose EXIF orientation gives the clockwise turn, and an `AVCaptureMovieFileOutput`, which writes
  into the file `CameraVideoTarget` names under `tmp/`, at HD (1280 × 720, `.high` where HD is not
  offered), with no metadata of its own and an audio input only while a recording with sound runs.
  CameraX's events are the output's delegate calls: `started` when it begins, the recorded length
  read every 100 ms for CameraX's `Status`, and `finalized`, usable when the output says the
  recording finished successfully (at the length limit, or the session interrupted in the
  background), as CameraX counts `ERROR_DURATION_LIMIT_REACHED` and `ERROR_SOURCE_INACTIVE`. The
  output stops on its own at the controller's limit (`maxRecordedDuration`), as the controller
  stops a CameraX recording. Each capture takes the device's rotation for a level horizon
  (`AVCaptureDevice.RotationCoordinator`), and neither output mirrors the front camera, as
  CameraX's `ImageCapture` does not. A bind that answers after a newer one is dropped. The frame
  never touches the disk and goes, with the recording's source URI, only to `PhotoCaptureActions`,
  which the chat's view model hands to the captured photo and camera video repositories.
- **Camera permissions.** Android asks for the camera on entry and, after a refusal, asks again
  from "Allow camera" until the user chooses "Don't ask again"; it asks for the microphone as the
  video mode first opens and again from "Allow microphone". iOS asks for each once, at the same
  moments: after a refusal, "Allow camera" and "Allow microphone" open Nyx's page in Settings, and
  the grants are read again when the screen is active again (`PhotoCaptureModel.onSceneActive()`)
  and as each recording starts, so a grant made in Settings takes effect on return.
- **Camera lifecycle.** Android rebuilds the screen on a configuration change, so a recording
  under way is stopped, and kept, first (`VideoRecordingController.onConfigurationChange()`); iOS
  rebuilds no screen, so a recording runs on through a rotation, and nothing calls it. CameraX
  binds to the screen's lifecycle; iOS stops the session when the screen disappears and binds it
  again, through a fresh model keeping the lens, the mode and the microphone's answer, when the
  screen appears again, as Android composes the screen afresh; the system interrupts it in the
  background, which finishes a recording and keeps it, as CameraX's
  inactive source does. The app lock leaves the screen mounted beneath the lock screen, where
  Android's lock leaves the activity, so the lock (`isAppLocked`) is a leave on iOS: the camera
  stops, a recording under way is discarded, and the screen closes. Android's back press closes
  the camera; iOS has none, so the close control and VoiceOver's escape gesture close it, and the
  navigation bar's back button and edge swipe are off while it is up. Android's `FLAG_SECURE`
  keeps the preview out of screenshots; iOS cannot refuse a screenshot, and the app's privacy
  cover hides the screen while it is recorded or mirrored.
- **Camera usage strings.** The camera reads `NSCameraUsageDescription` and
  `NSMicrophoneUsageDescription`, which `App/Info.plist` holds with texts that name the photos and
  videos and the sound of the videos; the camera's wiring adds nothing to them. The
  Android texts they stand for are `camera_permission_message` ("Allow camera access to take a
  photo. The photo stays in Nyx and is sent without its location or camera details.") for the
  camera and `attachment_voice_permission_message` ("Allow microphone access to record a voice
  message. The voice message stays in Nyx and is sent without metadata.") for the microphone;
  Android's camera has no rationale of its own for the microphone, only the line under a silent
  recording (`camera_video_without_sound`, "Recording without sound", with
  `camera_allow_microphone`, "Allow microphone"). The screen's refusal shows
  `camera_permission_message` with `qr_permission_allow_camera`, as Android's does.
- **Camera on a device.** `AVCaptureCameraTests` checks the adapter's pure parts, what it
  answers before it is bound and on a simulator, which has no camera, and when its session's
  microphone goes in and out, over a stand-in input. Not yet run on a device: the preview on both
  lenses and in each orientation; a photo upright from each of the four rotations and both lenses,
  and unmirrored from the front camera; a recording at HD with and without sound, its elapsed
  time, a stop from the control and the stop at the limit, and the microphone indicator off once
  it ends, whole or not, with the camera still up; the flip and the mode switch
  rebinding; a recording interrupted by the background and kept, and one discarded by the close or
  the lock; the grants made in Settings and read on return; the captures through the
  attachment pipeline, without their metadata; and the camera opened from a chat's attach sheet
  over the chat, its photo or video joining the selection, and closed by the app lock.
- **Viewer gestures.** Android zooms the image with `transformable` (pinch and pan together) and
  puts it back with `detectTapGestures`' double tap. iOS takes a `MagnifyGesture` and a
  `DragGesture` together, each change fed to `ImageZoom` as Android feeds its `zoomChange` and
  `panChange` (zoom held from 1 to 4, a pan only while zoomed in, the offset reset at 1), and a
  double tap that puts it back. Android's back press leaves the viewer; iOS hides the navigation
  bar, so the header's back control and VoiceOver's escape gesture leave it.
- **Viewer video surface.** Android draws the video on a `SurfaceView` made secure, so a screenshot
  or a screen recording shows black where the frames are, and attaches the player while the view
  is on screen. iOS draws it on an `AVPlayerLayer`, attached to the player while the view is on
  screen and detached when it leaves; there is no secure layer, so the app's privacy cover hides
  the screen while it is recorded, mirrored or captured, and a screenshot cannot be refused.
- **Viewer notices and progress.** Android shows the export's notices and "Couldn't be opened" as
  a `Toast`; iOS shows NyxDesignSystem's `Toast` over the bottom edge and posts it as a polite
  VoiceOver announcement, while the screen is active and the app unlocked, as the lock screen
  leaves the viewer mounted beneath it. Material 3's circular and linear progress indicators are
  drawn to their specification (a 40-point ring of a 4-point round-capped stroke with a gap to its
  track, and a 4-point bar with a gap and a stop dot), the linear one following the layout
  direction.
- **Scene phase and the process lifecycle.** Android follows `ProcessLifecycleOwner`'s `onStart` and
  `onStop` for the app lock, the socket's liveness and the notifications' alerts, and an
  activity's lifecycle for its screens. iOS follows `UIApplication`'s foreground and background
  notifications for the process (`ApplicationProcessLifecycle`, which the app lock, the liveness
  monitor and `forgetAlerts()` observe, in that order), and SwiftUI's `scenePhase` for the screens:
  a tab counts as shown, and the modal host's confirmations as collected, only while the scene is
  `.active`, Android's `RESUMED`.
- **Background tasks.** Android declares WorkManager's and JobScheduler's services in the manifest
  and schedules them at any time. iOS runs only the tasks `Info.plist` lists
  (`BGTaskSchedulerPermittedIdentifiers`), each registered with its handler before the launch
  ends (`NyxAppDelegate`), with `processing` among the background modes; the continued tasks'
  identifiers are wildcards, from iOS 26.
- **Notification taps.** Android routes a tap through a `PendingIntent` to `MainActivity`, whose
  intent carries a route and a token minted in the process, so a forged intent or a notification of
  an earlier process opens nothing. iOS hands the tap to the notification centre's delegate
  (`NyxAppDelegate.userNotificationCenter(_:didReceive:)`), only for the app's own notifications
  and the extension's wake alerts, and the kind in `userInfo` routes alone; the extension cannot
  know a token of the app's process. A tap before the scene was first active started the app and
  asks for its tab only; a later one also brings the main screen forward. In the foreground, a
  notification that alerts shows as a banner, and a wake's alert or a passive post goes to
  Notification Centre only, as Android posts them passively. The backup reminder is told apart by
  its category, not by a kind, and its tap leaves a request that the main screen turns into Create
  backup once the session is open (see Storage, the backup reminder); Android's non-exported
  trampoline activity does the same on its own.
- **Process death.** Android saves the back stack in the activity's state and restores it in a new
  process unless `ProcessInstanceState` drops it, and cleans its starting intent of deep links
  (`LaunchIntents`). iOS saves nothing: the router lives as long as the process, the app declares
  no URL type, user activity or restoration, and a new process opens on the start destination,
  the PIN for a set-up install (`ProcessDeathRestoreTests`, `MainActivityRestoreWiringTests`).
- **A launch on a locked phone.** A VoIP push or a background task launches the iOS app while the
  setup flag and the vault cannot be read. `NavigationViewModel` decides no start destination then:
  the check runs as the phone is unlocked, and a check that fails with a vault file on the device is
  `StartDestination.undecided`, which opens nothing and is checked again at the unlock and at the
  foreground. Welcome's "Set up" and "Restore" refuse to go on over such a vault too. So is a vault
  file that is no vault this build knows with no finished setup, where Android opens Welcome. A check
  that is undecided twice on an unlocked phone in the foreground shows `AppStartFailedView`, until a
  later one decides. Android reads both after the first unlock, so its check has no third answer
  (`NavigationViewModelTests`, `GetStartDestinationUseCaseTests`, `KeyVaultCommitTests`).
- **Exit app.** Android's "Exit App" on the security warning finishes the activity, and "I
  understand" on the lockout modal ends the process. iOS gives an app no way to quit itself: the
  high-risk warning has no "Exit App" button (`onExitApp` is nil) and stays until the user leaves
  the app, and "I understand" on the lockout modal closes it and leaves the screen in its lockout
  state (the countdown line, no PIN pad, no fingerprint button, the pad back when the lockout ends).
  Opening the app on a running lockout shows that state, not the modal.
- **Splash screen.** Android keeps its splash screen up for three seconds (`MainActivity`'s
  `setKeepOnScreenCondition`). iOS shows its launch screen until the first frame, then the app's
  background until the start destination is known, as nothing is drawn before Android's `NavHost`
  is composed.
- **UI tests.** Android's instrumented test starts the installed app as it is, with Compose's
  test rule. Each iOS UI test starts from a new install through `UITestLaunch`, which a debug
  build alone holds (a release build reads none of its arguments): it empties the
  app's container, so the install marker goes and `InstallReset` empties the Keychain as
  it does on a new install, where an in-memory Keychain would be the cleaner choice and a temporary
  database path. An in-memory Keychain would need `AppContainer` to take one, and the tests that
  relaunch need what the app stored to outlive the process. No clock of the app can be moved from
  outside it, so the lock test picks the shortest rung, 30 seconds, and waits it out, and the first
  lockout runs out in real time; the later rungs start from a stored total of wrong PINs the hook
  raises (never lowers, and never touches a running lockout). Every launch runs with no mediator,
  whatever the build names, so neither the onboarding nor a login dials one. The directory is the
  signed fixture, under a repository with no origin, verified as it is seeded and as the cache
  reads it with the fixture's key, which a debug build holds apart from the shipped trust anchors
  (`DirectoryTrustAnchors.fixtureAnchors`). The repository reads a clock fixed at the fixture's
  `generated_at` (`UITestLaunch.directoryClock`), since the system clock is past the fixture's
  expiry and the seeded directory would read as expired. The system's notification permission alert, which the app raises once per
  install after the terms' Finish or a login while the simulator has not decided, is answered with
  Allow by an interruption monitor whenever it stands in the way; no test checks it, as no UI
  test can reset a simulator's notification permission.
- **Screens under the top one.** Android composes only the top screen of the back stack, so PIN
  setup's `LaunchedEffect(pinSaved)` runs once. A SwiftUI navigation stack keeps the screens under
  the top one and draws them again as the stack changes, so `PinSetupScreen` tells its view model
  once it has moved on (`PinSetupViewModel.onNavigationHandled()`), as Welcome does; before, "Maybe
  later" on Biometrics led to About you and straight back to Biometrics, which `OnboardingUITests`
  found when it was run.
- **Back.** Android's system Back pops the stack from any screen. Each iOS screen draws its own
  header and back button, with the system navigation bar hidden; a pop the system makes, as the
  back gesture where it works, shortens the router's path, and the router pops its stack to match.
- **Invite links.** Android takes an https invite link whose payload is in the fragment as an App Link: a
  verified intent filter on an exported `InviteLinkActivity`. iOS takes it as a Universal Link:
  `onOpenURL` and `onContinueUserActivity(NSUserActivityTypeBrowsingWeb)` on the app's root view,
  both into `InviteLinkEntry`, which drops a repeat of the same link within a second (iOS can
  deliver one link through both). `App/Nyx.entitlements` carries `com.apple.developer.associated-
  domains` = an `applinks:` entry for the invite host. A link from another app opens the app only once that
  domain serves an `apple-app-site-association` file for the app's team and bundle id, which needs
  the Apple team nyx-ios does not have yet; until then a link works read from a QR code, and the
  entitlement does nothing. Neither app has a paste action for a link: Android's only mention of
  one is the KDoc of `QrScanSection`, and no string of it exists. The ad-hoc simulator build and the unsigned
  device build both pass with the entitlement; the simulator build's processed entitlements
  (`Nyx.app-Simulated.xcent`) list it, and the unsigned device build processes none, so the
  signed device build's is to be checked once there is a team. The AASA must list both paths,
  `/i` for an invite and `/v` for a contact verification link: a link whose path is not in
  the file opens in the browser, which shows nothing. There is no custom URL scheme. The codec is
  `InviteLinkCodec`, byte for byte as Android's (`java.net.URI` rules, 4096 characters of
  fragment), pinned with links the JDK made. One difference: a payload with a lone surrogate
  byte reads as three replacement characters where Java's decoder gives one, which no valid
  payload holds. `MainActivityRestoreWiringTests`, which keeps the app from taking a URL, lets
  through exactly the two handlers of `AppRootView` and the one associated domain.
- **Where an invite link waits.** The `PendingInviteStore` is one object of the app container,
  in memory only (never the Keychain). A link opened before onboarding or under the app lock
  waits in it; `AppShell.openInviteScreenIfNeeded()` opens the New Contact screen on top of
  the screen the user is on, with `launchSingleTop` and nothing popped, once the route is a
  post-onboarding one (`InviteScreenGate`), and its scan tab asks "Add <name>?". A link that is
  no invite shows `invite_link_invalid` on the app's banner (`QrErrorProvider`) where Android shows
  a toast. A QR code that holds a link goes through the same store as an opened one; the
  camera stops behind "Add <name>?", and a link the user answered, Add or Cancel, is not offered
  again until the camera has not read it for the scan cooldown. The shell asks the store whether a
  link waits each time the screen on top changes, and the store forgets one that lapsed after an
  hour, so a link that lapsed under the lock opens nothing.
- **The wait for the connection.** A scan, a typed code and a new code wait for the socket as
  Android's `AwaitInviteConnectionUseCase` does: 10 s, 60 s where the level goes through Tor, then
  `error_no_internet` without a network and `error_needs_connection` with one, and a link goes back
  into the store. It goes back too when the app locks while the flow still waits, so that Nyx asks
  about it again after the PIN and nothing is sent without a new tap on Add. Two differences: a link's flow and the Scan tab have a view model each here, so
  both put up the "Connecting..." notice (`ConnectingNotice`); and a typed code waits once its
  receive DID is known, so a DID with a link of its own is not waited for, and the DID made for a
  wait that fails is withdrawn.
- **Share to Nyx.** Android takes `ACTION_SEND` and `ACTION_SEND_MULTIPLE` in an exported
  `ShareReceiverActivity` and hands the intent's content URIs on, with a read grant, to the app. iOS
  has no such hand-over: a share extension is a separate process that has no supported way to open
  the app and cannot give it a URL it may read, so the share goes in two hops. The extension (`NyxShareExtension`,
  `ShareExtension/`) links NyxShareCore and NyxL10n only, copies what was shared into the app group
  `group.com.nyx.nyxchat` (`ShareInbox`: a batch directory `<epoch millis>-<uuid>` under
  `share/staging`, then renamed into `share/inbox` with its `manifest.json` once complete) and opens
  the app with a Universal Link that carries nothing (`ShareHandoff.appLink`), found through the
  responder chain, which Apple does not support. Where that does not open the app it posts a
  notification that opens the app (`ShareHandoff`, `share_notification_open_to_finish`,
  "Open Nyx to finish sharing", the same text locked or not), shows one message
  (`share_extension_tap_notification` when notifications may show, else `share_extension_open_nyx`,
  "Open Nyx to choose a conversation", or `share_error_cannot_share`). The
  app withdraws the notification once it has taken the share, or at an activation that finds no
  fresh batch left. Nothing the
  extension holds is a key: its entitlements are the app group alone, with no Keychain group, and it
  reads no row and no file of the app (`ShareExtensionKeyFreeTests`). The app takes the newest fresh
  batch once (`StagedShareIntake`: rename into `share/claiming`, validate the manifest, move each
  file into `PickedFiles` as a `nyx-pick://` source, offer a `SharedContent` to the
  `PendingShareStore`), when the scene turns active and when the PIN opens the session, and only
  while the session is signed in (`isFullyAuthenticated()` stands in for `IsSetupCompleteUseCase`,
  which is not ported: iOS has no launch that arrives before setup is known). From there the flow is
  Android's: `ShareTargetGate` opens "Share to" on top of the screen the user is on (with
  `launchSingleTop`, nothing popped), the picked conversation's chat takes the picker's place
  (`popUpTo(share_target, inclusive)`), and the chat claims the share and calls
  `ChatViewModel.onSharedIn`, which merges the text into the draft and adds the files through the
  attach pipeline's `addPicked`. The list of the picker is the chats, then a "Whistles" heading and
  the whistles, as Android's.
  - **Disk staging.** Android holds provider URIs in memory and copies nothing. iOS has to copy
    the files to hand them over: a batch holds at most `ShareLimits.maxItems` (10, the composer's
    limit), a document at most `ShareLimits.maxDocumentBytes` (100 MiB, the largest padded blob) and
    an image or video at most `ShareLimits.maxMediaBytes` (4 GiB, iOS's own bound on the copy), a
    text at most 20,000 UTF-16 units, which the extension reads from the file the provider
    hands over (`ShareItemParser.text(inFileAt:)`, at most `ShareLimits.maxTextBytes`), so a text
    of any size is never in memory whole. The share directory has `FileProtectionType.complete` and is
    excluded from backups; the folder around it, the app group's `Library/Application Support`,
    which the push state shares, is made with no protection of its own, so the push extension can
    still lock its state file while the phone is locked; a batch lasts 10 minutes on the wall clock (a batch dated more than a
    minute ahead counts as expired), after which the app deletes it (`purgeExpired()` at every
    start). The manifest is another process's, so the app validates it (size, version, item count,
    text length, a single-component file name that is a regular file, the per-route cap) and never
    takes a path from it. The extension never deletes anything of the app's side (`claiming`).
  - **A lock during the claim.** The app copies each staged file into `PickedFiles` (a clone on
    APFS) and removes the batch only once the share is offered. A lock that lands while the copies
    are made empties them (the generation moves on), and the sign-in check also reads the lock
    flag, which flips before the sign-in flag does; the batch then goes back to the inbox
    (`ShareInbox.release(_:)`) under its own age and the PIN finds it again.
  - **Who drops a share.** A lock cancels the waiting share (`PendingShareLockCleanup`) and the
    copies go with it (`PendingShareStore`'s iOS-only `onDropped`, which discards each `nyx-pick://`
    source); a logout cancels it and empties the share directory; the Welcome screen empties it
    too, as nobody is signed up. A share the user backs out of is dropped when the picker's view
    model clears (`onCleared()`, which covers the back gesture); one placed in a chat that is gone
    before it claims (15 seconds) is dropped; one nobody placed in 10 minutes is dropped at the next
    offer. `ChatViewModel` holds a share that arrives before its conversation and, if the
    conversation does not come in 3 seconds, hands the copies back and shows
    `attachment_error_not_available`; clearing the view model hands them back as well (an addition
    to what Android's hook has, since the copies are the app's).
  - **Several chats.** As Android's (`ShareToChatsUseCase`), with these differences. The copy in
    `PickedFiles` goes at a lock or the next start, so an item not yet prepared then fails in its
    chat as "Source no longer available", as a composer send does; a chat that got its copy of the
    ciphertext is not affected. VoiceOver offers no "Select" past ten chats, where Android's action
    reports failure. The system's back gesture leaves the picker and drops the share even with a
    selection on; the arrow of the search bar leaves the selection first. Two passes can prepare
    side by side (a chat with a mailbox has a lane and locks of its own), so `ItemPreparer` holds a
    picked source under a lock of its own from the read of the row to the release, where Android
    settles the two with `nameFile` and another try.
  - **Links.** A shared web link arrives as `public.url` and becomes text, a `file://` URL is
    refused (the extension takes bytes only from a provider's file representation, never from a URL
    it names), and a text file that Files hands over (it registers a text type and its file URL) is
    a document.
  - **The App Group.** Android needs none. iOS reuses `group.com.nyx.nyxchat`, the group the
    notification service extension and the app already share, rather than the
    `group.co.nyxchat.ios` of the older plan.
  - **The activation rule.** `NSExtensionActivationRule` is a dictionary, never `TRUEPREDICATE`,
    which Apple refuses: up to 10 images, movies and files, text, and one web link
    (`ShareExtensionKeyFreeTests`). Audio shares as a file; whether the system offers Nyx for a
    voice memo is on the device checklist.
- **Names in the modals.** Android sets a name another person chose through
  `BidiFormatter.unicodeWrap`, and the invite modals keep their title to two lines with an
  ellipsis (`InviteConnectionModal`, `InviteLinkConfirmationModal`). iOS wraps the name in a
  first-strong isolate and its end (`BidiIsolate`, U+2068 and U+2069) and sets `lineLimit(2)`; the
  `DisplayNameSanitizer` Android's incoming invitation and the link confirmation take strips both
  characters from a name first.
- **Sharing an invite.** Android writes the QR PNG into the export directory and shares its URI.
  iOS hands the link text to a `UIActivityViewController`
  (`ActivitySheet`) once the code is marked exported, so no file is kept. SwiftUI's `ShareLink` has
  no hook before the share, and a code that left the device without being marked would let its
  accept pass for an in-person scan.

- **Accent gradient.** Android's own bubbles, glass rings and primary colour take
  `NyxTheme.colors.accentBrush`, a `Brush.linearGradient` of the palette's `accentStops` from
  `Offset.Zero` to `Offset.Infinite`, and the scheme's `primary` and `surfaceTint` are the palette's
  `accent`. `NyxPalette.accentBrush` and `glassRim` (hand-written) draw `accentStops` and
  `glassRimStops` as a `NyxGradient`. Compose's infinite offsets are the box's far corner, so the
  gradient runs corner to corner of the shape it fills: a unit point from (0, 0) to (1, 1), which
  `LinearGradient` takes as it is. `gen_tokens.py` also reads a named `sp` constant a style uses as
  its size (`ChatTextSize`, `NyxTypography.chatMessageBody`), and the attachment tile's two height
  tokens, which Android no longer declares, are gone: `PictureFrame` keeps its 120 and 320 points
  as its own constants until the chat stream replaces the tile's sizing. `TokenParityTests` checks
  the palettes and the schemes against the manifest, and by hand against the values typed in the
  test.
- **Haze.** Android's Haze, a blur of what lies under a composable, is `.ultraThinMaterial` in
  iOS, layered as `GlassStyle.glassBackground(in:frosted:)` layers the composer's glass: the
  material under the tint and the ring. A `frosted` floating button (`GlassButton(frosted:)`)
  blurs what scrolls under it; the Chats and Whistles "+" buttons frost, except under their own
  menu modals, where the modal's blur takes over (`ChatsUiState.newChatButtonIsFrosted`,
  `WhistlesUiState.newWhistleButtonIsFrosted`). The chat screen's Send and voice buttons, which
  Android frosts in `8bfdfee`, frost the same way (`GlassButton(frosted: true)`, in `ChatComposer`
  and `VoiceRecordButton`). Every modal blurs the screen behind it: the Settings tab's three, the
  chat's own (`ChatUiState.isAnyModalShowing` and the export menu; see Chat modals' blur below),
  the organisation page's link
  confirmation (`OrgDetailUiState.isModalVisible`), the attachment viewer's export menu and its
  confirmation (`AttachmentExportUi.isModalVisible`; a video's own surface is not part of the
  SwiftUI content and may not blur) and the security warning (see Security warning). Haze blurs
  with its own radius and tint; `ModalBlur`'s radius stands in for it, as it does for every other
  modal.
- **Chat modals' blur.** Android's `251b729` gives each chat sheet's backdrop a Haze state of its
  own, since Haze 0.6.2 redraws its source only when an area is added, moved or restyled, or when
  the last area goes: a sheet that took the composer's state left its blur on screen after it
  closed. iOS has no Haze state and no such redraw: the chat blurs its header, banner, list and
  composer together with `ModalBlur`'s radius while `ChatScreen.isBlurredBehind` holds, which is
  `ChatUiState.isAnyModalShowing` (the attach sheet, a whistle warning, the members sheet, the
  removal and leave confirmations, the chat menu, the close-whistle and delete confirmations) or
  the export menu or its confirmation (`AttachmentExportUi.isModalVisible`). A flag that clears with
  its sheet clears the blur, which `ChatHazeSourcesTests` reads; Android's areas on two Haze
  states are not modelled.
- **Voice note speed and seek.** `AttachmentMediaPlayer.setPlaybackSpeed` sets the `AVPlayer`'s
  `defaultRate` always and its `rate` only when it is not 0, since setting a rate above 0 starts
  playback, and the controller sets it before `prepare()`, so a paused note keeps the speed it
  starts at (`AVAttachmentMediaPlayerTests` plays real `AVPlayer`s through both). The controller
  sets the speed on every player it opens, as Android's does; the viewer's controller never
  changes it from 1. A stored speed outside 1, 1.5 and 2 falls back to 1. Android's slider
  `SetProgress` is VoiceOver's adjustable action here, in steps of a tenth of the note
  (`SeekTrackAdjustment`); a touch on the track is `SeekTrackGesture`, where a tap seeks, a drag
  past the slop follows the finger and seeks where it lifts, and a press held past the long-press
  time selects the message, or raises the export menu where it cannot be selected, and seeks
  nowhere. A press that goes more up and down than across
  before the slop is the list's scroll and seeks nowhere on the lift, as Android's loop cancels
  once the list consumed the move. The track claims its touch from the row's swipe to reply
  (`EnvironmentValues.rowDragClaim`, `SwipeToReplyDrag.claim()`), as Android's `swipeToReply` gives
  up on a move a child consumed. A seek on a note that is not open waits for the player's length
  and lands on its first `.ready`; `AVAttachmentMediaPlayer` tells the state again when the time
  control status moves, so a note told to play before it loaded tells `.ready` as Media3 does, and
  the controller also lands the seek when sound starts. Whether a scroll that begins on a track
  reaches the track's gesture at all is SwiftUI's and is not checked on a device.
- **Recording strip.** While a voice note records, held or locked, the composer's field holds
  nyx-android's `RecordingStrip` (`ui/chat/components/RecordingStrip.kt`), which its desktop
  phone and desktop compose: the red dot, the time and the waveform, then the cue to slide towards
  the start edge while the mic is held; once locked the bin stands first and Send in the mic's slot.
  The dot pulses on both phones. On iOS the strip comes only once the press has lasted a long press,
  so a tap shows "Hold to record" alone. The cue keeps its size: on iOS the waveform gives way to it,
  down to nothing, and where it still does not fit (large text, a narrow phone in a long language) it
  takes a line of its own; Android moves the cue to its own line when fewer than six bars of the
  waveform are left. Held, VoiceOver cancels through the
  mic's "Cancel recording" action. The field stays under the strip, hidden and taking nothing
  typed, so the keyboard stays up (`ComposerTextView.takesInput`). The time and the levels are in
  `VoiceMeter`, not in `ChatUiState`, so a sample redraws the strip alone; it keeps 128 levels,
  Android's `VOICE_LEVEL_BARS`. Cases in `VoiceRecordingStripTests`.
- **Pending voice note player.** The held note plays from its draft file through the container's
  `AttachmentViewStore`, which answers a `draft-` id from `VoiceDrafts` before the attachment
  store: the draft's playback item is a row shaped like a message's item, in the encrypted state,
  that resolves while the draft is open or sending, and stops resolving once it is taken, discarded
  or the session locks. No decrypted copy outlives the draft: the player reads the file through
  `BlobDataSource`, as every item is. The strip draws the player where Android does, with no
  balloon around it and a surface of its own on the chip and on the warning; with picks only, the
  strip keeps the composer's glass at the large corner.
- **Key copy of a draft.** Android's `BlobDataSource.open` zeroes the row's key copy
  (`item.blobKey?.fill(0)`). A `Data` cannot be wiped in place (a copy that is mutated is a new
  buffer), so iOS does not claim it: each open takes its own copy of the draft's key and the draft
  stays whole, which `DraftPlaybackTests`' `each open gets its own key copy and the draft stays
  whole` replaces Android's zeroing case with.
- **Square picture frames.** Every picture bubble, a single photo or video and each page of an
  album, is one square of the bubble's content width (`AttachmentBubbleDefaults.tileWidth`,
  `mediaFrameHeight`), the picture cropped to fill it, as Android's is. The frame that followed the
  picture's shape between two height caps, and its two literals, are gone from `PictureFrame`.
  `aspectRatio` still shapes the viewer's video, and `organisationImageAspectRatio` stays for the
  organisation's image tile.
- **Album pager.** A page is a `ScrollView` over a `LazyHStack` that snaps by one page, in place of
  Compose's `HorizontalPager`; its cells are placed by the frames `AlbumModel.frames` gives, a
  gap apart, in place of weights. The dots are one element, "Page 1 of 3", announced politely as the
  page changes, and "Next page" and "Previous page" are named actions, both always listed and the
  one at an edge doing nothing, as Android's. The album's one line is `AlbumModel.statusLine`:
  what cannot come right (a picture that did not decode, or a terminal state), then an
  organisation's verdict or any failure, then any state. A touch on an album with more than one
  page claims the row's swipe to reply while the finger is down (`EnvironmentValues.rowDragClaim`),
  as Android's pager keeps its drag; a swipe over the album is not checked against it on a
  device.
- **Viewer paging.** The viewer's pages are the pictures and videos of the item's message, a
  counter ("2 / 6", read to a screen reader as the cell's own label) in place of the title, and
  the page the scroll position is on becomes the item on screen as it moves onto it: Android
  waits for the pager to settle (`settledPage`), and iOS 17 has no scroll-phase callback.
  Only the page on screen owns the player; another video shows its poster. A drag pans the
  picture only while it is zoomed in (`ImageZoom.canPan`); at rest it is the pager's swipe. A zoomed
  picture reports it (`ImageZoomedKey`) and the pager is `scrollDisabled` meanwhile, as Android's
  `canPan = { scale > 1f }` consumes the pan; a page that leaves the screen is put back unzoomed.
  Whether the pan then stays with the picture is not checked on a device.
- **Text auto size.** Compose's `TextAutoSize.StepBased(minFontSize, maxFontSize, stepSize)`
  picks the largest size, in steps, at which the text fits one line. SwiftUI scales the text
  continuously (`lineLimit(1)` and `minimumScaleFactor(minFontSize / maxFontSize)`,
  `TextAutoSize`), so the text can come out up to one step larger than Compose's, and a text that
  does not fit at the smallest size is cut off with an ellipsis in both. The New contact tabs
  (11 to 16 sp, in steps of 0.5) and Create group's button (14 to 20 sp) use it.
- **Equal-width rows and Compose columns.** A Compose `Row` of children with `Modifier.weight(1f)`
  gives them equal shares whatever their labels measure; `EqualWidthRow` does the same
  (`EqualWidthRow.childWidth`), its children at the top as a `Row` with no `verticalAlignment`
  puts them, or centred where the Android row says `CenterVertically` (`verticalAlignment:
  .center`). The New contact tabs (centred) and Create group's two buttons (top) use it. The
  invite modal's two buttons do not: Android gives them fixed widths, 148 dp and 140 dp, and
  iOS an `HStack` of the same (`InviteConnectionModal.cancelWidth`). A Compose `Column` measures its unweighted
  children in order, each with the height the ones above left, and hands the weighted ones the
  rest; `ComposeColumn` with `composeWeight(_:)` does that, which a `VStack` cannot, as it gives
  each child an equal share. The PIN screens use it. Compose's text stops growing at 200%, where a
  Dynamic Type size does not, so a child can be measured in what the ones after it leave at their
  smallest (`composeShrinks()`): the login's greeting and instruction are, scrolling
  (`ShrinkingScroll`), so the keypad stays on the screen at the largest accessibility size; PIN
  setup's and Change PIN's title and subtitle are too (`PinEntryBody`,
  `PinEntryBodyTests.keypadStaysOnScreen`), under their header. A `weight(1f, fill = false)` child that takes what it needs up to a maximum
  is a `layoutPriority(1)` child with a `maxHeight` whose siblings are fixed at their own height
  (`fixedSize`), as the terms box on the Terms screen: a `VStack` measures its highest-priority
  child first, so the siblings would otherwise be squeezed before the box gives up any height.
- **Keypad layout.** The PIN keypad sizes itself from the room it is given
  (`PinKeypadMetrics.fitting`, Android's `pinKeypadMetrics`): 72 point keys 25 apart when four rows
  and three columns fit, and the keys and gaps shrunk together, to no less than 48 points a key,
  when they do not; a parent too small for 48 points gets a keypad that overflows it, never ovals
  (`PinKeypadLayout`, a `Layout` that gives each key a square of one size). A digit is drawn in
  proportion to its key, 28 over 72, and not scaled again by the text size setting
  (`PinKeypadMetrics.digitSize`). Every PIN screen draws `PinEntryBody`, whose keypad is sized from the window alone (width less
  the gutters, height less the header's budget, the status slot, the touch-target-high submit row
  where the format has one and the bottom padding), so its keys are the same on PIN setup, change
  and duress PIN, the login and the step-up prompt, and the keys' shadow is transparent in the
  light palette. Its status line has a slot two lines of Inter 14 over a 20 point line
  (`PinStatusSlot`) at least; it grows with a longer message, so a message that comes
  or goes moves neither the dots nor the keypad. Android's tests of this, `PinKeyboardTest`,
  `PinEntryBodyUiTest` and `PinSetupContentUiTest`, are `PinKeypadMetricsTests`,
  `PinEntryBodyTests` and `PinScreensLayoutTests`, which read the
  frames of a laid-out view through `LayoutHost` (NyxTestSupport) where Android's read semantics
  bounds.
- **Sheet layout.** Create group and the invitation sheet put their title, avatar and field in a
  scrolling area as tall as its content while the room allows and no taller
  (`ShrinkingScroll`, Android's `weight(1f, fill = false)` with `verticalScroll`), with the buttons
  fixed under it, so the keyboard leaves the buttons in sight. The QR code is a square as wide as
  the column, 380 points at most (`QrGenerateSection.contentSide`), where the 400-point frame it
  replaces left bands above and below it on a narrow phone.
- **Header search buttons.** The Chats and Whistles headers leave the search button out while
  there is nothing to search (`ChatsUiState.showsSearchButton`, `WhistlesUiState.showsSearchButton`)
  and keep its place with `MaterialIconButtonSpace`, so the header keeps its height when the first
  row arrives. The place is the 40 point square of iOS's `MaterialIconButton`, whose 48 point touch
  target is outside its layout, where Android's `minimumInteractiveComponentSize()` spacer is 48 dp.
- **Keyboard and short screens.** "About you" gives Next 16 points above the keyboard while it is
  up and Figma's 80 points otherwise (`AboutYouContent.actionsBottomPadding`); the keyboard's own lift is the safe area's. The Terms screen's box takes
  at most 355 points and gives up height to the actions on a short screen. Start whistle's Send
  floats at the bottom of the page over a fade from the page's colour, 45% down it
  (`SendFooter.fadeStop`), with the form scrolling under it and ending its own padding above it.
  Send is a bottom safe area inset of the form, so the form keeps clear of it by the footer's real
  height, and the fade runs on under the home indicator to the screen's edge, where the form
  does not show below the button (`sendFooterCoversTheBottomSafeArea`).
- **Tab bar glass.** Android's `9c9b622` lays the main screen out taller than the room it is given,
  so the tab bar's glass runs on under the system navigation bar to the screen's edge with the tabs
  above it. iOS's glass is the bar's background with `ignoresSafeArea(edges: .bottom)`, which does
  the same under the home indicator (`BottomNavigationLayoutTests`); the tabs sit above it and the
  tab content's bottom spacing is the bar's own height.
- **Tab bar height.** The bar is 68 points, a 48 point tab with 10 points of padding above and
  below, as Android's since 8df374f0 (`NyxDimensions.bottomNavHeight`; it was 80 and 20, and
  `BottomNavigationLayoutTests.barHeight` pins it).
- **Pick-one lists and Background delivery.** Every single-choice list ends its row in
  `SelectionMark` (a fixed 24 point slot: a hairline ring unselected, the glow checkmark selected),
  which VoiceOver does not read; the row keeps `.isSelected` (language, lock timeout, Tor bridges).
  Android's Background delivery cards and push-app picker sheet have no iOS counterpart: iOS has
  one APNs switch row and UnifiedPush is not ported.
- **Toggles.** A switch that is on is white with a dark thumb (`SettingsToggleRow`:
  `onBackground` track and outline, `background` thumb), as Android's `6258bae` draws it.

- **Error text.** Android keeps the text of an error out of its logs, results and banners:
  `04652f8`, `9493796` and `20a8474` name a failure by its class (`javaClass.simpleName`), type
  the group refusals (`GroupFailure`), leave Navia's text and cause out of `NaviaManager`'s
  initialisation failure, and show the chat's load error and every QR banner as a string
  resource. iOS does the same with Swift's types:
  - `errorTypeName(_:)` (`NyxDomain`) is `javaClass.simpleName`: an `AppError` by its kind, or by
    the `GroupFailure` it carries, any other error by its type. Every log line and every result
    of a failed operation names an error by it, and a line never passes `error:` to `NyxLog` nor
    interpolates an error or its text (`LogPrivacyGuardTests`, which scans every source of the
    app and the packages, with an allowlist that says why each use stands and a count that fails
    when one goes or another comes). The scan reads a fallback after the error
    (`error?.message ?? "null"`), a name of any error's kind (`appError.message`,
    `error as NSError`), the arguments of a log call outside its strings (`verbose` included:
    `throwableMessage(_:)`, a text property, a reflection), and Navia's own message through
    `failureMessage(of:)` or `naviaMessage(of:)` in any string.
  - `NameOnlyError` (`NyxFoundation`) is an error that is written by its name alone, by
    `LogSanitizer.describeError(_:)`, `errorTypeName(_:)` and `throwableMessage(_:)`, and drops
    out of a domain error as its cause (`toAppError()`): Navia's `DidCommError`, which
    `NyxNavia` marks as one (its case name), and every other failure of the bindings, a Rust
    panic (the bindings' `UniffiInternalError.rustPanic`, a `LocalizedError` with Rust's text)
    among them, which `NaviaBinding` throws as its type's name (`NaviaFailureName`,
    `NaviaBindingFailureTests`), because its message and its reflected description
    both quote DIDs, keys and paths (`GroupFailureTests`, `NameOnlyErrorTests`,
    `NaviaManagerErrorReadingTests`, `NaviaRepositoryImplTests`). Android's `DidCommException` is
    read by its class where its message would be, case by case.
  - `GroupFailure` (`NyxDomain/Group`) is Android's `GroupFailure`, one case for each of its
    classes, with Android's fixed texts. The repository answers it as `appError`, a general error
    with the failure as its cause, where Android's result holds the `GroupFailure` as the
    throwable itself; the Navia error of a refused pack is named by its type in the failure
    (`Failed to send invite: CryptoError`) and travels no further.
  - `NaviaInitializationError` carries its message, `Failed to initialize Navia: <type>`, and
    neither the Navia error's text nor the error itself; Android's `RuntimeException` carries no
    cause either.
  - `BannerMessage` is NyxDomain's (which takes NyxL10n for it) and has the one case,
    `resource(_:formatArgs:)`. `QrErrorProvider` carries it, `QrGenerateViewModel` shows
    `error_no_internet`, `error_unknown_error`, `qr_generate_error_no_profile` and
    `invite_error_qr_generation_failed` (with the attempts), `InviteLinkEntry` shows
    `invite_link_invalid`, and `ChatUiState.error` is an `L10nKey`, `error_unknown_error`, for a
    chat that fails to load. The scan screen's errors were fixed cases (`QrScanError`) already.
  - `MediatorControlClient.typeName(of:)`, which named a type where `errorTypeName(_:)` did,
    is gone: one name for an error everywhere, so Navia's errors read by their case on the socket
    too.
  - `localizedDescription` is read where the system's own text of a biometric prompt is the
    message (`BiometricsDevice`), which Android's `errString` is; the guard lists it. No screen
    shows it.
  - The R8 rule of `20a8474` (`-keepnames class * extends java.lang.Throwable`, which keeps the
    class names a release log carries) has no iOS counterpart: Swift keeps its type names, and a
    release log reads them as a debug one does.

- **Tor over `URLSession`.** OkHttp takes a `Proxy` and a `Dns`; `URLSession` takes neither.
  iOS routes a session through the SOCKS port with `URLSessionConfiguration.proxyConfigurations`
  (`ProxyConfiguration(socksv5Proxy:)`, iOS 17) on the IPv4 literal `127.0.0.1`, with
  `allowFailover` false, so a dead port is an error and never a direct dial. The name goes to the
  proxy as a name (SOCKS5 address type 3, which `TorHttpTests` reads off a listener) and Tor
  resolves it. There is no resolver hook to put a tripwire in, so the guard is the check
  that reads the wire, plus `OnionNameRefusal`, a `URLProtocol` that fails an onion name on every
  other session of the app before the system resolver is asked. A URL protocol does not see a
  WebSocket task, so a WebSocket dial of the app is held to its own allow-list instead: the pinned
  session refuses a host no pin names, and `TorSession` applies the dial policy.
- **ATS and the onion hosts.** Android generates its network security config from the hosts (`generateNetworkSecurityConfig`). An
  Info.plist dictionary key cannot be a build setting, so the `NSExceptionDomains` of ATS (cleartext
  HTTP for exactly the hosts of the build, no subdomains) are written into the built plist by
  `scripts/tor/onion_hosts.py`, which also fails a build whose list `OnionHosts` would drop. The
  phase runs after the plist is processed and before the app is signed, so its script sandbox is
  off for the app target (`ENABLE_USER_SCRIPT_SANDBOXING = NO`); no other script runs there. The
  source `Info.plist` holds no exception, which `TorWiringTests` checks.
- **Linking, and when the library loads.** The `.so` of navia-tor loads at the first call on
  Android. `navia_torFFI.framework` is dynamic, so dyld maps it when the app launches; nothing in
  it runs until `TorController` makes the manager, which only a start, a port, a wipe or a
  listener does. go-pt's static archive reaches the app as `NaviaPT.framework`, embedded and
  signed with the other. A binary target carries no linker settings, so `NyxTor` links `resolv`
  for go-pt.
  Xcode embeds the archive as a stub framework with the Info.plist gomobile wrote (minimum OS 100.0,
  identifier `NaviaPT`), so `fetch.sh` sets the minimum OS to the app's 17.0 and the identifier to
  `com.nyx.navia.pt` in each slice (`fetch-test.sh` runs it on a plist as gomobile writes it), and
  `NaviaInstallTests` checks every installed framework against the project's deployment target. A
  build installed before that change fails the check until `fetch.sh` runs again.
- **Sockets of a suspended app.** iOS can close the loopback listeners of a suspended app, which a
  process on Android never loses. go-pt reports a transport whose listener died as failed
  (`NaviaptState`), and navia-tor's accept loop keeps retrying on a dead socket, so its port still
  looks open. `TorController.start` with the bridges of the running session is the foreground
  check: it restarts the session when a transport it started has failed or an open SOCKS port
  refuses a connection (`LoopbackPortProbe`), which gives new ports and a new generation, and
  leaves it alone otherwise. A caller calls `start` on every return to the foreground,
  after `setDormant(false)`. A port that `closePort` closes at the moment of the check can look
  dead and cost one restart.
- **UniFFI async ignores cancellation.** A cancelled caller of `start`, `openPort`, `stop` or
  `wipe` still waits for the native call that has begun. So `TorController` re-checks
  cancellation after each step of a start and undoes what ran (the listener, the client, the
  transports), and runs `stop` and `wipe` on a task no caller's cancellation reaches.
- **Tor's files and the protection class.** Android keeps them in credential-encrypted storage.
  iOS puts them in `Application Support/tor`, excluded from backups, with
  `completeUntilFirstUserAuthentication` on every directory and file (readable from the first
  unlock after a boot). `complete` would fail the client's own opens while the phone is locked, which
  Arti does when its directory manager reopens its cache; `TorDirectories.protect` applies the class
  again after the client has made its files and after it stops. The simulator keeps no class, so
  `TorDirectoriesTests` and `TorControllerTests` read what `RecordingFileManager` was asked for.
- **Dormant.** `TorController` keeps the flag and applies it after a start succeeds, so a client
  that starts in the background sleeps and one that starts after a resume does not. `dormant(false)`
  with nothing running keeps the next start awake. navia-tor's own flag is on the manager, and the
  manager is made on demand, so the flag never reaches a manager that does not exist.
- **Onion address checksum.** Android has its own `Sha3256` because its JCA has no SHA-3; CryptoKit
  has it from iOS 26 and the app's minimum is iOS 17, so `NyxOnion` has the same Keccak code, checked
  against the published addresses of services that run today (`OnionHostsTests`).
- **go-pt's licences.** The app's open-source screen is not built yet; `THIRD_PARTY_NOTICES.md` lists
  the 59 Go modules and the texts, Apache NOTICE files included, are bundled in `NyxTor`.

### Update banner and error handling

- **Update banner.** Android's flexible update is Play's `AppUpdateManager`: it downloads in the
  background and offers "Restart to update". The App Store has no such flow, so the iOS banner has
  one Update button that opens the store page and a close button that remembers the build.
  The newest build is the soft update the mediator names at each AUTH, and an urgent one cannot be
  closed. Without an App Store id the banner still shows, without its Update button.
- **Whistle open resend.** Android replays a `whistle-open` the mediator never confirmed and
  says so when the source gives up (`ResendUnconfirmedWhistleOpensUseCase`, `chat_resend_whistle_failed`).
  iOS has no resend yet, so a pending whistle open still waits, and `chat_resend_whistle_failed`
  has no trigger on iOS.
- **Capture session errors.** A session that stopped for a reset of the media services is
  started again, in the QR scanner while it is on screen and in the camera while it is bound; any
  other runtime error leaves it stopped. Neither raises a `cameraError` state of its own.
- **Share extension.** A share whose files could not all be copied into the app says so
  after the list is offered. The extension itself has no Cancel and no timeout yet.
- **Notes.** The Android "Unknown" sender name of a group message is a literal on Android as well, so
  it is not localised here either.

### Pre-launch security items (iOS audit IA and IB)

The iOS side of nyx-android 81e0209, item by item.

- **IA1, app integrity.** The signing-team check (`expectedSigningTeam`, a placeholder that rated
  every release build critical) and the file-name heuristic over the bundle are gone from
  `AppIntegrityChecker`; the checks that remain (bundle identifier, installer, debuggable flag,
  hooking libraries, simulator, debugger) rate at most medium, with a hooking, debugger or debuggable finding
  alone enough for the warning (`AppIntegrityCheckerTests`, `SecurityManagerTests`). Android's
  signature check (A1) is not on Android's main yet.
- **IA6 = D8, notification texts.** A chat, a whistle and an unreadable wake show the neutral "New
  message" (`WakeTexts.key(for:)`); only a connection has its own text. The Settings description of
  background delivery follows (`settings_privacy_background_delivery_description`;
  `scripts/l10n/ios_overrides.json` keeps the Apple wording, and its new `drops` field lists the Android format specifiers an iOS text leaves out: the
  call text, which iOS never shows).
- **IA7, keyboards.** A keyboard of another app can send what it reads to its developer once the
  user gives it Full Access. Android asks the keyboard not to learn
  (`IME_FLAG_NO_PERSONALIZED_LEARNING`); iOS cannot ask, but the app can refuse it:
  `application(_:shouldAllowExtensionPointIdentifier:)` answers `false` for the keyboard extension
  point while a composer that must not show its text to one is on screen
  (`ThirdPartyKeyboardPolicy`, a counter of blocks, one per composer on screen;
  `.blocksThirdPartyKeyboards(_:)`). A whistle composer and the start-a-whistle field always
  block; an ordinary chat blocks when the Settings switch "Incognito keyboard" is on (off by
  default, Android's name and description strings). A setting that cannot be read blocks, and a
  chat whose conversation is not known yet is treated as a whistle. Autocorrection is off where
  the keyboard is blocked (`ComposerKeyboard`). The keyboard in a view already on screen is
  replaced when the system next asks, which is when the field takes focus.
- **IA10, the clipboard.** Copying a link writes it `localOnly` (no Universal Clipboard to another
  device) and with an expiry of 60 seconds (`SensitivePasteboard`), where Android marks the clip
  sensitive. iOS has no per-app clipboard flag beyond these two options.
- **IA12, Argon2 floors.** An archive's header and a key vault's parameters are read only inside
  64 MiB to 128 MiB (the vault 256 MiB), 3 to 10 passes and 1 to 4 lanes (`ArchiveHeader`,
  `KeyVaultFile`, `BackupCrypto`). Android's archive reader takes the same range now
  (`ArchiveHeader.MIN_MEMORY_KIB`), and the headers of the regenerated fixture carry the 64 MiB of
  the first recovery phrase vector, so `ArchiveHeaderFixtureTests` and `BackupCryptoFixtureTests`
  read every header as Android does; a header below the floor is refused in `BackupCryptoTests`.
  The header read has no switch that turns the floors off.
- **IA13 = D9, no passcode.** Without a device passcode the app warns and never blocks: a card in
  onboarding (terms), in both restore screens and in Settings' security section
  (`NoScreenLockCard`, `settings_security_no_screen_lock` and its description). Android's row
  opens the system's screen-lock settings; iOS has no URL for the passcode page, so the card is
  not a button and `settings_security_no_screen_lock_action` is unused. A state that cannot be
  read (`LAContext` answering anything but `passcodeNotSet`) shows no warning
  (`PasscodeDeviceLockState`).
- **IA14, the transport.** `remote-notification` is not a background mode: a wake is an alert push
  that the notification service extension rewrites, and no `didReceiveRemoteNotification` handler
  reads a silent one (`AppBundleTests`). The the old storage host entry of `NSPinnedDomains`
  and the Google Trust Services pins are gone (see IB9); `ATSPinParityTests` holds ATS to
  `CertificatePins`. The build's mediator host must be the pinned host: `BuildMediatorHostTests`
  reads `Config/Mediator.xcconfig` (and the example) and fails when it names a non-`wss` URL or
  a host no pin names, as Android's `verifyReleaseMediatorUrl` fails a release build. iOS has no
  Gradle task to fail a Release build with, so the check is a test, and the socket refuses an
  unpinned host at run time anyway (`PinnedSession.refusal(for:)`).
- **IA15, a reinstall.** The Keychain outlives the app, so a new install used to find the push
  keys and the push state of the old one in the shared group. `InstallReset` now takes what else
  to erase (`alsoErasing`), run after the Keychain services and before the marker is written; the
  app passes `AppPlatform.erasePushKeysAndState()`, which the device wipe uses too
  (`InstallResetTests`, `PushEraseTests`). Android's keystore and preferences go with the app.
- **IB1, logos and avatars.** Pictures load through `RemoteImageLoading`, an environment value the
  design system reads and the app sets to `OrgLogoFetcher` (`NyxAttachments/Directory`), the port
  of Android's `OrgLogoFetcher`: `https` at the mediator origin, host and port, over
  Tor to the mediator's onion service, by the path of the URL (`DirectoryTransport`); no redirect;
  at most 256 KiB, refused by
  `Content-Length` before a byte is read and cut off one byte past; JPEG or PNG by the first bytes;
  decoded by `HardenedImageDecoder`; nothing cached. Where Android restricts organisation logos
  only and leaves a person's picture to its image loader, iOS sends avatars through the same
  fetcher, so a peer-chosen avatar URL on another host is never requested and the initials stay
  (`OrgLogoFetcherTests`, `RemoteImageLoadingTests`). With no loader set (a preview, a test) no
  picture is fetched.
- **IB6 = D7, link previews.** Off by default, with the Settings switch (see Link previews).
- **IB7, connectivity.** The fallback request of a path the system neither validates nor reports
  down is `GET /health` on the mediator origin over the pinned session, a 200 counting, no
  redirect, and false without an HTTPS origin (`MediatorHealthProbe`, the port of Android's
  `MediatorHealthProbe`), where it was a `HEAD` of `https://www.google.com`. No third-party host is
  asked, whatever the network.
- **IB9, one transport.** `BlobTransport.gcs`, `BlobTarget.gcs`, the `gcs` half of `BlobUrlPolicy`
  and `BlobHttpClient`, `followsGcs` in `BlobControl` and the Google pins are deleted: a grant is
  asked for over `[relay]`, a grant that names any other transport is a bad reply, and a stored
  upload target that starts with `gcs ` reads as none (no migration: nothing is live).
- **IB14, dead code.** `NaviaRepository.unpackMessage` is deleted; the socket manager unpacks
  through `NaviaManager`.
- **R3, the ratchet.** The same wire, rules and limits as Android's R2b (`65bdf2f`, with
  `packSelfProbeIfOpen` of `d1be400`): every peer frame is sealed in a per-pair Olm session at
  `NaviaManager`'s pack choke point, except `init` and the whistle `open`; a ratchet frame decrypts
  inside the inbox journal's admit transaction; `rk` bundles travel in the QR code, the invite, the
  group invite and the whistle accept; groups are capped at 100 members; the ratchet tables never
  leave the device (`ExportScope`). Where iOS has no counterpart: Android's trust-ping self probe
  (the release probe on iOS is a redial), so `packSelfProbeIfOpen` has a manager method and a test
  (`NaviaManagerRatchetTests`) and no caller. Where the code is built differently: the sessions
  live in GRDB, the engine is Navia 2.0.0's `RatchetEngine` through `NaviaRatchetCrypto`, and the
  modules' cycles (NyxNetwork receives, NyxNavia packs, NyxData implements both) are broken with
  the ports `RatchetReceiving` and `RatchetPacking` and lazy closures. `ratchet-v1.json` is
  navia's own known-answer file (navia 2.5.0's, sha256 6af4e23c, with its row in `PROVENANCE.md`),
  replayed in `RatchetVectorsTests`; nyx-android has no fixture of
  its own for the ratchet, since its tests run over a fake engine.

### Local lock hardening

The iOS side of nyx-android cd482b1 and e2698d2.

- **IA3, the lockout clock.** The lockout deadline is stored on the monotonic clock
  (`MonotonicClock`, the boot id and the time since boot) and the attempt is written before the
  vault is asked; a write that fails refuses the check. The ladder is 5 attempts, then 1 min, 5 min,
  30 min, 1 h and 24 h repeating (`AppConstants.Security`). Changing the date and time settings
  does not shorten a lockout (`PinAttemptManagerTests`).
  A lockout that ran out is ended in the record at the first read that finds it so, with the
  counts kept, so a reboot after it does not start it again; the wipe of a phone reloads the
  attempts from the emptied Keychain, so the next account does not inherit a count or a lockout
  (`PinAttemptManagerTests`, `BackupReminderWiringTests`).
- **IA4, the PIN.** A PIN is exactly six digits (`PinPolicy`), checked at its sixth digit; there
  is no choice of format. The vault's file is `complete`, so while it cannot be read (a lock that
  runs with the device locked) the biometric flag answers as of the last read
  (`KeyVaultDuressTests`).
- **IA5, step-up.** Creating a backup, sending to another phone and turning biometrics on ask for
  the PIN again (`PinStepUp`, a full-screen cover; every `require` asks anew, and a wrong PIN counts
  against the same lockout as the login's). The file picker of a backup opens only after it.
- **IA2, the lock in the background.** The deadline is the user's "Lock after" choice, as on
  Android, measured from the move to the background on the monotonic clock: a return inside it
  from another app asks no PIN, a return after it does. The app lock runs a background task
  (`UIApplication.beginBackgroundTask`, `AppLockBackgroundTime`, `UIKitAppLockBackgroundTime`) to
  send the receipts owed and to lock at a deadline that falls inside it, waiting for the session to
  close before it ends the task. Android's lock alarm closes the keys at the deadline even in a
  frozen process; iOS has no such wake, so the session (the `KeyGate` keys, the SQLCipher
  passphrase, Navia) is closed before every suspension and parked
  (`AuthenticationStateManager.park(closeAfter:)`):
  - when the device locks while the app is in the background (`protectedDataWillBecomeUnavailable`,
    `ProtectedDataSource`, `UIKitProtectedData`), at once, and as the app leaves when the device
    locked with the app on screen. A device lock parks, as on Android, where it does not lock;
  - when the task's expiry (about 30 s) comes, or at once when the system grants no task;
  - when a session starts while the app is already in the background, as after a PIN check that
    outlasted the trip there, with the device locked or no background task held: at once, and where
    a call is answered or on, once that call is over.

  The park is the lock's close plus a one-time resume ticket (`SessionTicket`,
  `KeychainSessionTicket`): a random 32-byte key held only in the process's memory, and
  `nonce || AES-256-GCM(key, dbPassphrase || naviaSeed)` (92 bytes) in a Keychain item of the
  service `com.nyx.nyxchat.resume` in the app's private group (not the one the notification
  service extension reads), `WhenUnlockedThisDeviceOnly`, never synchronized. The login screen
  shows in place of the stack, which keeps the screens aside (`NavigationEvent.parkToLogin`), and
  shows only a spinner while the session is parked. The return to the foreground is the one place
  that redeems the ticket, after the deadline check: inside the deadline the ticket is redeemed
  (once, and given up whatever it holds), the database and Navia open again as at a PIN, minus
  Argon2, and the screens come back (`restoreParked`), with no PIN; past it the lock gives the
  ticket up and the PIN follows. A deadline less than 10 s away (`expiryLockMargin`) locks in place
  of the park. Every lock (the deadline, a duress PIN, the presence erase), a logout and a PIN give
  the ticket up; a push, a call or a background wake never redeems it, and a parked session is a
  locked one for each of them. A call answered while parked waits at its PIN step until the
  return resumes the session. A device lock that comes while a resume runs parks the session again
  once the resume ends. The screens of the hidden chats are not put back. A ticket the Keychain refuses, at the park or the redeem, leaves the
  PIN. A process iOS ends takes the key with it: its item opens nothing and goes at the next park,
  lock or PIN, and the install reset and the device wipe empty the service. A resume is no unlock: the
  presence check only looks (`PresenceLooking.refusesResume`), restarts no count, and refuses the
  redeem once its first reminder is out or its erase is due, so the PIN confirms presence. Inside the deadline there is no PIN prompt, so no
  duress PIN can be typed there, as on Android.

  | Attacker | Before the park | With the ticket |
  |---|---|---|
  | Locked phone after first unlock, suspended process, memory read | both keys in memory | the ticket's key only; the item's class key is evicted at the device lock |
  | Before first unlock, reboot, process ended or crashed | nothing | nothing |
  | Unlocked phone, no exploit | no PIN inside the deadline, PIN after | the same; the deadline check gives the ticket up before any redeem |
  | Unlocked phone, kernel read of memory and Keychain | the keys, also past the deadline | the key and the item until the process next runs (Android's alarm closes this; iOS cannot); not worse |

  CryptoKit keeps a copy of the ticket's key in its `SymmetricKey`, which no wipe reaches. Only the
  privacy cover hides the screens while the app is away, and only while "Screen security" is on
  (the default). A running backup or an engaged call defers the close as before
  (`BackupWorkHold`); a resume meanwhile drops the close it deferred
  (`KeychainSessionTicketTests`, `AuthenticationStateManagerTests`, `AppLockObserverTests`,
  `NavigationEventTests`, `LogInViewModelTests`).
- **IA9, the privacy cover.** The cover is a `UIWindow` above `.alert`, shown on
  `willDeactivate` of its scene (`PrivacyCoverWindow`), so share sheets and pickers are covered in
  the app switcher's snapshot too. The overlay in the view hierarchy only stands in until the scene
  is known.
- **IA8, file protection.** `tmp/` (plaintext staging) and `picks/` are `completeUnlessOpen`;
  `attachments/` (ciphertext) stays `completeUntilFirstUserAuthentication`, so a transfer can go on
  in the background; the exports directory is `complete`; the share inbox was `complete` already
  (`AttachmentFileStoreTests`, `PickStagingTests`, `ExportDirectoryTests`, `ShareInboxTests`).
- **IB10, inbound bounds.** The socket manager counts the frames and characters (UTF-16 units)
  the inbound stages hold (`InboundBudget`): at 1024 frames or 8 Mi characters it pauses the
  transport (`WebSocketTransport.setReadPaused`), which then does not ask the task for another
  frame until the stages drain. Android's OkHttp pushes frames and so drops one and closes with 1013;
  a `URLSessionWebSocketTask` is read one `receive()` at a time, so nothing is dropped and the
  mediator waits in the connection. A frame over 5 MiB of UTF-8, measured after the binary
  frame's decode, closes the socket with 1009 and is queued nowhere.
- **U29, the duress PIN.** The vault is NYXKV2: it always carries a duress block, random while
  unset, and one Argon2 run derives both keys, so a duress unlock costs what a normal one does.
  Typed at the login, a step-up or Change PIN, the duress PIN crypto-erases first (`DuressWipe`: the
  vault file, the PIN MAC key, the biometric wrap key), then closes the session locally, deletes
  the app's data and restarts on Welcome like a fresh install. It makes no network call. Changing
  the PIN clears the duress PIN. Settings, Security, Duress PIN, behind the step-up; the screen's
  note (`duress_pin_biometric_note`, iOS only) says Face ID or Touch ID skips the duress PIN.
  A push wake at an erased install (no token, no registration, no device push key,
  `PushState.holdsInstall`) shows the neutral text and writes nothing: an APNs alert always shows,
  where Android posts nothing.
  The container's wiring (`DuressWiringTests`: the lock's background task, the duress erase over
  the app's wipe) and the silence of the erase (`DuressSilenceTests`, the port of
  `DuressSilenceTest`: no log line, no logout, no note, no login branch) are pinned.
- **IA11, the login screen.** The login state holds no name and no avatar (`hasUser` only), and
  the greeting has no name. The display name, the avatar and the mediator DID are in the
  encrypted database's `account` table (`AccountStore`, one row; column-only upserts), behind the
  KeyGate: nothing reads them before the PIN opens it, and a read while it is closed throws
  `NyxDatabaseError.closed`. The user has no id and no account creation time, as Android's `User`
  has none, and the `websocket_did` key is gone too. The Keychain item `user_prefs` keeps what the
  lock screen needs before the PIN opens anything: the PIN attempts and lockout (the check itself), the biometrics choice
  (whether to offer Face ID), the setup flag (login or onboarding), the app lock timeout and the
  language code (the lock screen's own text), and the other settings strings and numbers, none of
  which identifies the person. The login view model asks
  `GetLockScreenProfileUseCase`, which reads the Keychain only. Onboarding opens the database
  (`openDatabase`) before it saves the name, avatar and PIN; `KeyVault.create` deletes the stores
  of an unfinished one. A backup still carries `display_name`, `avatar` and
  `my_did_for_mediator` under Android's keys: the exporter reads them from the account, the
  importer writes the mediator DID there and leaves the profile to `saveOnboardingProfile`. Every
  reader of the DID (the socket, the control client, the QR scan, the invite and whistle
  repositories) waits for the open database and fails closed on a closed one: no second DID is
  minted. The notification and share extensions link no module that reaches the account
  (`NSEKeyFreeTests`, `ShareExtensionKeyFreeTests`), so they never read it. Android keeps all
  three in `user_prefs` outside its PIN gate and reads the name and avatar before unlock
  (`LogInViewModel.kt`): a follow-up for nyx-android.

### Hidden chats and multi-select

nyx-android's `6842dc6`. A conversation or a whistle can be hidden behind a secret code, and the
chat list, the Whistles list and the hidden list select several rows at once.

- **The code.** Settings, Security, Secret code, behind the PIN step-up: four to eight ASCII digits,
  entered twice (`HiddenCodeViewModel`, `HiddenCodeScreen`). The row reads the same whether a code
  is set or not. The `hidden_code` table holds one row of a 16 byte salt and a 32 byte tag,
  `HMAC-SHA256(HKDF-SHA256(data keys, "nyx-hidden-code-v1"), salt || code)` made inside the key
  vault (`KeyVault.hiddenCodeTag`, `KeyVaultHiddenCodeTests`): no code is stored, and with no keys
  held (a locked app, or after a duress unlock) there is no tag and nothing matches. The match
  always makes one tag and compares it in constant time, over a per-process random stand-in row
  when no code is set, so the work shows neither whether a code exists nor the shape of the query.
  A guess budget of 20 distinct wrong code-shaped candidates (`HiddenCodeRepositoryImplTests`) ends
  at the app lock (`AppLockCleanup`, `HiddenWiringTests`) and at a new code; the right code is
  refused while it is spent. Words and short numbers cost nothing from it.
- **What hides.** `conversations.is_hidden` takes a row out of the chat list, the Whistles list,
  the chat-list search (people and messages), the recent contacts, the contacts derived from
  conversations, the share targets, the storage list and the app-wide unread badge
  (`ConversationStoreTests`, `MessageRepositoryImplHiddenTests`, `ChatsSearchIntegrationTests`).
  `getConversationsIncludingHidden` stays for what must still find a hidden row: the chat opened
  from a notification or from the hidden list, and the whistle close at a transfer
  (`CloseOpenWhistlesUseCase`). A hidden whistle posts the chat notification kind, "New message",
  while the socket is open, so the shade and the screen it opens say nothing of a whistle
  (`NotificationKindTests`). A push wake is the limit, as on Android: a hidden whistle's DID is
  still advertised as class `whistle`, which the mediator keeps marked whatever is advertised
  (nyx-android's push protocol), so the wake alert carries the `whistle` kind and its tap opens
  the Whistles tab (`ReceiveDidAttributesReaderTests`).
- **Reveal.** Every non-blank query of the chat-list search is asked of `MatchHiddenCodeUseCase`
  once its 300 ms pause runs out, so a wrong code is an ordinary search. The right one shows one
  "Hidden chats" row, which an edit of the query drops at once. Tapping it reveals the hidden list
  (`HiddenReveal`, process memory only), closes the search and opens `HiddenChatsScreen`; the
  reveal ends when the chat list is shown again, on Back from the hidden list and at the lock, and
  the hidden list closes itself the moment it does (`ChatsViewModelHiddenTests`,
  `HiddenChatsViewModelTests`).
- **Multi-select.** `ConversationSelection` (NyxDesignSystem) is Android's `ConversationSelection`:
  a long press enters it, a tap toggles, the last deselect leaves it, and the actions are
  `ConversationActions.available` for the rows selected (`ConversationActionsTests`). A mixed
  selection of muted and unmuted rows mutes. Delete and Close whistle ask one confirmation for the
  whole selection and run one conversation at a time in jobs the list going away does not cancel.
  Hide asks the secret code in a one-field sheet (`SecretCodeEntrySheet`), not the PIN: the right
  code hides, a wrong code and a dismissed sheet close it with nothing hidden and no message, and
  an answer that comes after the selection was left is dropped. With no code set the PIN is asked
  instead, followed by the sheet that sets one, and the code and the first hide are one
  transaction (`SetHiddenCodeUseCase`, `HiddenCodeRepositoryImpl.setCode`). The sheet draws on the
  guess budget of the search (`MatchHiddenCodeUseCase`). Marking a chat read
  or opening it clears a mark set by hand. The chat's own menu keeps Chat, Mute, Unmute, Delete and
  Search; Android's Call, Forward, Favourite and Hide entries are gone with it. The sheet of a
  recent contact takes the same actions one row at a time (`ConversationSelection.actOn`).
- **The hidden note to self.** An account has one note, hidden or not: `getNoteToSelf` ignores
  `is_hidden`, so the chooser's Note to self finds a hidden note instead of making a second one,
  and revealing a note has nothing to fold. Tapping Note to self while it is hidden opens the same
  code sheet through `NewConversationRoutes.openNoteToSelf(askCode:)`, on the Chats and the
  Whistles tab, and only the right code opens the chat, which stays out of the lists. With no code
  on this install (a restored archive) it asks the PIN and the sheet that sets a code instead, then
  opens (`NewConversationChoicesTests`, `MessageRepositoryImplNoteToSelfTests`).
- **Schema.** The three changes of Android's schema 22 that these features need (`is_hidden`,
  `marked_unread`, `hidden_code`) are part of `AppDatabaseSchema`'s Room 38 (`room_38.json`).
  `hidden_code` is device-local and never exported (`ExportScope.excludedTables`), as the
  `scope` section of the backup fixture, written by Android's own `ExportScope`, says.
- **Differences.** The note to self (see Platform differences, Note to self) is kept out of the
  selection actions as on Android. The code is typed into masked fields on the system's number
  pad with autocorrect off and third-party keyboards blocked (`blocksThirdPartyKeyboards`), which
  is what `NoPersonalizedLearning` is on Android; the chat-list search bar takes the same two
  settings, since the code is typed into it.

## Linked devices at Maximum

While the main device is at Maximum, a linked device asks it for no invite code to show, no scan
or word code, no new group, no joined group and no group invite: each ask on the link pair, with
the DID or the frame the main device makes right after it, would tie the two for the mediator.
`RootRequests` holds it on both ends. The linked device goes by the main device's level as far as
it knows it (`DeviceStore.mainLevel`, below), and asks while it knows none; the main device goes
by its own level (a level that cannot be read is Maximum), also for a 1.0 linked device, and
answers `main-only` before any work. The buttons
stay, and the tap says `maximum_from_main_device`; a group invite keeps its own
`group_invite_from_main_device`. A `contact` item of a group we are a member of answers the
invites to it that wait on the linked device (`BackupImporter.fileContacts`). nyx-android makes
the same changes.

At Maximum a linked device makes a DID of its own only for a chat made after it was linked: the join
makes none, and a `contact` item marks its new chat or rejoined group (`new-chat:<conversation id>`
in `sync_revs`, which no backup carries). The DIDs are made one per gap of the chat moves, the
latest chat first; the chats of the snapshot get none by themselves. Until a chat has its DID, a line stands in
place of the composer (`linked_chat_not_set_up`, `linked_chat_being_set_up`). A `device-keys` report
goes three hours after it was queued or later, one root's per pass and device, at Maximum on a
link-up the sweep dialled (`SweptLinkUp`, `MailboxDialMarks`), or on any link-up of the pair once
it has been late for a drawn 3 to 5 days (`SyncOutbox.reportLate`). The sweep takes the link pair
for one overdue for a drawn 1 to 4 h of open app, each stretch counting 10 minutes at least, after
10 minutes open, or after 2 to 3 where the wait was used up before (`LinkReportSweep`). A new
mailbox is written from a drawn 2 to 8 h after the list first names it (`FirstWriteWait`), on a
link-up of the sweep or on the one opening its chat dialled (`OpenedLinkUp`); until one of those
the sealer holds everything from it, answers to a wake included, and the line stays. The two sends that pass
no sealer are held the same way: a ratchet `init`, and call signals. Such a chat neither rings nor notes a
missed call here (`CallInbox`, `MediatorCallSignaling`), and a group call on the seat is neither joined, started
nor announced (`GroupCallManager`, `GroupRings`). A mailbox still up when its hours end is hung up and dialled
by the sweep at its own turn, unless a call or a transfer is on it (`MailboxScheduler`,
`MailboxDialer.awaitingFirstWrite`). Below Maximum, a chat whose DID is a mailbox no list names yet keeps the
line until one does (`ChatSetups`). While whether a DID is a mailbox cannot be told, Navia still opening
after an unlock and no row saying so, nothing is said of a chat that hangs on it: no line, no dialog and no
mark that one was seen; it is read again once the session is open, and the reads that only keep a chat out of
the forward targets and the call button count it as not set up until then. nyx-android answers from the rows
while Navia is closed and counts a DID without one as no mailbox. None is made while
the link pair was up in a drawn 10 to 40 minutes; while one is ready and waits for that, the app
does not dial the pair by itself for up to three sessions (`LinkPairQuiet`). A linked device
whose link pair is no mailbox makes none at Maximum and reports none (`DeviceMinter`).

At Maximum the person of a linked device may ask for one chat that is not set up (`ChatSetups.ask`,
`DeviceMinter.ask`), from "Use on this device" in its menu or from the dialog that also opens by itself at the
opening of such a chat: once where it only explains (`setup-seen:<conversation id>`), and once more where it
offers (`setup-offered:<conversation id>`), each mark set when that dialog is closed; never in the chat of a
blocked contact. It is offered where the link pair is a mailbox and
the main device has said in a `settings` item that it keeps reports (`holds_unmoved`, noted as
`main-holds-unmoved`). The report of an ask keeps no time and moves no gap (`kept_report_asked`), and neither the
report nor the new mailbox waits (`setup-asked:<DID>`, `FirstWriteWait.hasten`, `MailboxScheduler.serve`). The
chat says "Setting up…" from the tap on, and two minutes after the ask that the app has to be opened on the main
device. The ask runs in its own task, so leaving the chat takes nothing back. A mailbox made for a chat that no
device row names is closed when the next session opens (`DeviceMinter.closeUnnamed`). A report says its DID is a
mailbox (`mailbox: true` on the `device-keys` item, absent otherwise). At Maximum the main device keeps such a
report for a root that is no mailbox (`held-keys:` in `sync_revs`) and takes it once the chat has moved or the
level is lower (`OwnDeviceLists.takeHeld`); one without the member is taken as it comes, so a DID that is no
mailbox is filed under the root as it stands and left behind at the move. At Maximum a linked device neither
reports nor uses again a DID that is no mailbox: an ask drops it and makes a mailbox, and a queued report of it
does not leave and brings up no dial (`SyncOutbox.reportsOfMailboxes`); the next pass at Maximum drops it with its
DID (`SyncOutbox.dropPlainReports`, nyx-android's `droppedAsPlain`), so the chat reads as not set up and an ask
makes a mailbox.

The row of an incoming invite is each device's own, so an `accept-group` ask names it by `group`
and `inviter` (the invite's group DID) beside `group_id`, which keeps the asker's row as 1.0 sends
it. The main device accepts its own row of that invite, answers done when it holds none and is in
the group already, and otherwise reads `group_id` as a row id (`AccountRootOps.acceptGroup`).

A device linked below Maximum has a link pair that is no mailbox, and gets one only by being linked
again (`RelinkAtMaximum`, as nyx-android's). The sheet of a raise names such devices, and its yes
asks for the PIN; the yes is noted before the level changes (`relink-owed:<id>` in `sync_revs`) and
the devices are unlinked once `storeRaise` holds, at the change or at the next session
(`AccountLevelCatchUp`). A level that did not take unlinks nothing. A yes for a device that is gone
already, or that the removal refuses, is forgotten; one that could not be carried out stays. An
account at Maximum already is asked once (`RelinkSheet`, over the app past the PIN); "Not now" keeps
the device (`relink-kept:<id>`), with a note on its row and, on that device, under Linked devices.
No chat moves either way while an unlink is owed or a device is not asked about. Linked devices do
not follow from a root that is no mailbox onto a mailbox: their rows are retired and no list under
the new root names them. The write that moves them queues the old root's list naming none, and what a move
queues goes out after that write (`RebindLists.sendMoved`). At Maximum its lists and ring tokens leave a mailbox
pair only on a link-up the sweep dialled, or once they are days late (`SyncOutbox.Send.swept`,
`kept_for_sweep`); a linked device forgets and closes a DID of its own that a newer
list names no more (`DeviceStore.forgetDroppedDid`), and the chat can be asked for again. A root that is a mailbox is told to no device whose pair is none: no
`contact` item of its chat, no DID of the device filed under it, no list. A removal signs no list of
a root no chat has, and a list of a move is signed anew when the devices it names are no longer the
ones there are (`list-resigned:<root>`), which the contacts are then owed. A move whose list was not
settled before the session ended is settled by the next (`list-unsettled:<root>`). At Maximum a
removal writes the pair of the removed device at once, and what the other devices are owed waits for
their own turn (`UnlinkDeviceUseCase`, `OwnDeviceLists.withdraw`).

iOS differs: a linked device has no Unlink button on Linked devices, so the note there stands alone;
if the list of that sheet's devices cannot be read, the raise shows no sheet and says it failed; a
tap beside the asking sheet, or a swipe, answers nothing and it asks again when the session next
opens, and the sheet takes no tap in its first second in front. Below Maximum nyx-android tells a
device whose pair is no mailbox of a mailbox root (`MayBeTold`); here none is told at any level.

## Linking a computer

Linking sends no contact a frame of its own. `OwnDeviceLists` queues each peer's `devices` row
quietly, as nyx-android does, and it goes behind the next frame to that peer. Two things release it
sooner: a linked device's ask `announce {conv, at}`, and a message of that peer the mediator took
within 10 s by this phone's clock (`StaleListRelay`), also when no linked device is left. A removed
device's list is owed the same way and wakes no phone of its own. Only for a device the person says
was lost or stolen, in the remove dialog or afterwards, does it leave at once
(`UnlinkDeviceUseCase`, `atOnce`; `DeclareLostUseCase`): the queued row keeps that (`removal`), and
at Maximum its mailbox owes it, so the sweep takes it. A list that waits for a contact's own linked
device keeps no mailbox dialled.

The main device serves `announce` outside the inbound pipeline, one at a time for a chat
(`RootRequests`). The answer is `{announced}`, the chat, with `owed` naming whose list could not
leave: nothing is packed for a recipient with no session (`releaseDevices(conversationId:)`). The
linked device takes an answer with `announced` also when no ask waits for it any more, as after a
lock; one without is taken only by who waits. An ask more than 10 minutes old releases nothing and
is answered `stale` with this phone's `now`, by which the next one is written (taken only from the
answer to an ask still waited for and that young); at Maximum the answer is `main-only`. An ask of a
device removed since it was queued releases nothing.

Until the contact can know it, a linked device sends it no `init` and offers it no call
(`Introductions`): it has been heard from, or the main device has answered `announce` for the chat
without naming it (`unsupported` counts: such a main device announces at linking). A contact still
owed is asked for again after 30 s, doubling to 15 minutes; an answer that comes late counts, unless
the app was locked since. A message that waits looks unsent on the linked device. Nothing of this
is stored: each connect finds the waiting pairs in the stored messages, and a contact that does not
answer is sent an `init` once on the first day and then once in seven. A join of a group call asks
first, for up to 3 s, and goes on. A call hung up while it asks sends neither its offer nor an
`end`. Only a direct chat or a group is ever asked for, never a chat with an organisation. At
Maximum and on the main device nothing waits.

A callee that was offline can still get a linked device's offer ahead of the list queued for it, and
drops it as an offer of an unknown DID: `CallInbox` does not hold such an offer until the queue of
the connect is taken, on either app.

## Privacy level of a linked device

A linked device goes down to the level of its main device and no lower; picking a lower one says
`privacy_lower_on_main`. What the main device told and what was raised on the linked device are
held apart, each with the rev of its `settings` item (`DeviceStore.mainLevel`, in `sync_revs`,
which no backup carries): what was told when that has the higher rev, else the higher of the two.
A level told under a rev more than 366 days past the receiver's clock is refused. The main device
queues its level for a device it links, ahead of the snapshot, answers a linked device's level with
its own, applied or not, and tells it as a session opens when the one it last told is missing or
another (`AccountLevelCatchUp`, which on a linked device takes a higher level of the main device
over instead). What it says so by itself takes the rev it holds plus one, without the clock, so it
outranks no change a linked device made meanwhile; a name that waits in its queue is rewritten to
one it takes from a linked device (nyx-android's `docs/protocols/groups.md`). A linked device's
raise the main device cannot take over is kept and tried as a session opens. It goes once a takeover
finds it in force and stored, when the person picks a level there (before that level moves), and
with the last linked device. The middle level is "medium" here and "tor" from an Android in a
`settings` item; each reads both (`PrivacyLevel(deviceName:)`). A stored level the main device
cannot read, or a name it does not know, is told to nobody, as a session opens or as an answer, and
counts as no takeover (`MediatorRouteRepository.isLevelKnown`). The main device keeps the outcome of
the last asks that made something (`take-code`, `create-group`, `invite-group`, `accept-group`), so
a frame that runs again makes nothing twice; it keeps nothing of what they made, and no `show-code`
or `history` answer (`RootRequests`).

iOS differences: a raise is kept in `SyncOutbox.settingsChanged`, before the item is queued, where
Android keeps it after; a level or a role that cannot be read lowers nothing.

## Devices in step

The sync items and their rules are nyx-android's (`docs/protocols/groups.md`).

- The main device passes what it took from a linked device on to the other linked ones
  (`SyncOutbox.passOn`): `sent`, `read`, `conv`, `local-delete`, `picture` and the name of
  `settings`. Such a row carries `relayed` in its body, which is never sent. It goes with its
  chat, with the timer of its message and after 30 days, at most 2,000 wait for a device, and no
  pass behind a frame on a pair still bound as a mailbox sends it back.
- A name is ordered by `name_rev` and renames the account and our rows in every group
  (`ControlOutboxRepositoryImpl.takeDisplayName`).
- `picture` is our own picture, or the one chosen for a contact. It is decoded and encoded again
  (`AvatarMaker`) before it is stored or passed on. One saved or removed here meanwhile, told
  apart by its bytes, stays and is told again above the item's `rev`. The `rev` is kept only once
  the item is queued for the other devices, as for `conv` and `settings`; nyx-android takes a
  picture's as it writes it.
- `conv` carries `share_avatar` (off only, taken whatever the `rev`) and `unread`, each with the
  act alone. A queued `conv` row replaces the older one of its chat, unless that one tells of such
  an act; nyx-android appends each.
- Nothing of a whistle is queued for a device.

## Calls of a linked device

The rules are nyx-android's (`docs/protocols/calls.md`).

- Ring tokens given again: the first item from a linked device that only an app which keeps ring
  tokens writes (`ids` on a `read`, `sent_at` on a `sent`, on the link pair or a chat's mailbox)
  makes the main device queue it the account's name and level under the revision held (the item goes
  also with neither, under 0, for the `holds_unmoved` it carries), then the
  token of every chat (`RingTokenSync.giveAgain`), once, noted in `sync_revs` as
  `rings-again:<device id>`. A move of a chat, ours or the contact's, gives the token of the new
  pair (`forgetGiven`, `OwnDeviceLists.settle`, `DeviceListIntake.applyRebound`). None of it leaves
  as a frame of its own.
- At Maximum a linked device takes part in a call only from a mailbox of its own (`LinkedCallRule`):
  asked where a call is placed, answered, rung for or granted TURN (`SessionCallDevices`,
  `MediatorCallSignaling`), for a group seat (`DeviceGroupCallSeats`), by the call buttons
  (`ChatSetupDirectory.observeNoCall`) and by the advertise (`ReceiveDidAttributesReader`). A call
  or a group ring to such a DID neither rings nor is noted as missed (`AppContainer.isCallHeld`),
  and what the main device tells of its level advertises the DIDs again
  (`SyncEffects.mainLevelMoved`).
- A level raised during a 1:1 call refuses every signal after it, so no end reaches the other side,
  and media already connected runs until it drops. A group call already joined goes on.

iOS differences: a refused DID is advertised with no peer to ring, where nyx-android advertises it
as before.

## Closing a removed device's DIDs

The rules are nyx-android's (navia's `docs/protocol.md`, 5.15 and 7.6; `docs/protocols/mailboxes.md`).

- Linked device: every DID it reports goes with a closing it signed (`LinkedClosings`,
  `LinkedDeviceClosings`, `close` in `device-keys`, `closings`). A mediator's `closed` answer to
  its sign-in wipes it only when the closing verifies for that DID (`LeaveWhenClosed`).
- Main device: keeps them in `device_closings` (`ClosingStore`, `DeviceClosings`, the account DID
  one per device), and at a removal presents them with `did-close` (`OwedCloses`,
  `MediatorDidCloser`), on a main connection or on a mailbox's own link. Those on a mailbox are
  held unless the person says the device was lost or stolen; a held one goes below Maximum, and at
  Maximum only after that choice (`UnlinkDeviceUseCase`, `atOnce`; `DeclareLostUseCase`,
  `OwedCloses.hurry`). At Maximum the account DID goes only for a device with another DID on the
  main connection. A closing whose mailbox is over is left out (`MailboxStore.isOver`). A held
  closing the mediator did not take stays held, its wait kept in memory (`OwedCloses.later`).
- The removal is stored whole, in one transaction, before anything is sent, and the `unlink` is
  owed over the pair until the mediator takes it (`UnlinkDeviceUseCase`, `OwedUnlinks`).
- Linked devices: a device that never gave a closing says so on its row (`link-accept` with
  `closings`, `gives-closings:` in `sync_revs`; `DeviceStore.uncuttableDevices`). The remove dialog
  offers "lost or stolen" beside Remove. While contacts are not told of a removal, or closings are
  held, a line under the list says it (`RemovalStatus`, without blocked and hidden chats), and is a
  button for that same choice while it would still send something. The choice asks for the PIN.
- Contact: a device the mediator answers as closed is not heard until its root sends its list
  (`DeviceDirectory.closed`), and no list tag goes to that root meanwhile. A call that rings hands
  the caller the list it is still owed (`CallerListRelease`).

## Group admin handover

The rules are nyx-android's (`docs/protocols/groups.md`, "Handing the group over").

- Receiving: `GroupRepositoryImpl+Admin` (`resolveAdmin`), with the leave and removal paths of
  `GroupRepositoryImpl`; the `adm` mark in `RatchetSealer`, `RatchetService` and
  `StoreRatchetPeerDirectory`.
- Sending: `GroupRepositoryImpl+Leave` names the successor and `group_leave_outbox` keeps it for
  the retries. A linked device does not leave a group the account administers.
- Screens: `SuccessorChooser` in the leave sheet and the delete dialog, `GroupAdmin` and
  `LeaveAsAdmin` behind them (`ObserveGroupAdminUseCase`, `AskSuccessorUseCase`), the member sheet
  of a group without an admin, and the member picker of a new group with the same members.
- The notification service and the share extension run none of it.

iOS differences: a held leave wakes itself while the connection that queued it is up, where
Android waits for the next one; the choice of who takes over, asked at a delete from the list,
shows a nickname where there is one, where Android shows the name from the group.

- Account delete (`groups.md`, "At an account delete"): `HandOverGroupsUseCase`, run by
  `DeleteAccountUseCase` once the mediator is reached and before the first `account-close` page,
  for at most 10 s; the delete screen lists the groups with the next admin.

## Lifetime from the App Store

- **iOS only.** `com.nyx.nyxchat.lifetime` is a non-consumable given with an offer code and never sold: it is in
  `StoreProducts.entitling`, not in the plans `offers()` lists. Settings, Subscription and the paywall have "Redeem App
  Store code", which shows Apple's own sheet while the app is unlocked; a linked device and a Lifetime holder have no row.
  Android has no such product: its lifetime is a code of ours.
- **On both apps.** Lifetime held beside a store plan that still renews says to cancel that one in its store
  (`SubscriptionStatus.lifetimeBeside`). iOS shows Lifetime once the App Store's Lifetime is held and the plan is
  cancelled, except a family plan, whose codes are managed in it until it ends; Android, and iOS with a lifetime code of
  ours, show the plan until it ends.

## Before launch

What the shipping build still needs, each found by a stage that could not settle it:

- Give the shipping build its mediator: `BASE_URL_WEBSOCKET` and `FIXED_MEDIATOR_DID` now come
  from `Config/Mediator.xcconfig` (gitignored, as nyx-android's `.env` is), which
  `Config/Base.xcconfig` includes for Debug and Release; a CI or archive build has no such file
  unless its job writes one before it builds, and without it the build names no mediator (see
  Network, Endpoint).
- Keep the Release build green, for the simulator and for a device: the optimizer runs only
  there, and it has crashed on code every Debug build and test accepts (`BlobResourceLoader`'s
  request identity, a SIL verifier failure in `OwnershipModelEliminator` under Xcode 26). The
  gates in DEVELOPMENT.md build both (`-configuration Release`, `generic/platform=iOS Simulator` and
  `generic/platform=iOS`); the simulator slice is arm64 only, as Navia's is, through the
  project's `EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`.
- Run the real-device checks of the Keychain access control and the vault under Keys, which the
  simulator cannot make: the biometric item's invalidation by a changed biometric set, the
  `LAContext` that waits for the session lock, the file protection of the vault, and the unlock's
  time on the oldest supported iPhone. Until then only the query-shape tests
  (`KeychainBiometricKeyStoreTests`) cover the access control.
- Run the UI tests once on an erased simulator, so the notification permission alert shows and
  its Allow path, which `AppUnderTest`'s interruption monitor answers, is exercised; no UI test
  can reset a simulator's notification permission.
- Run the device transfer between two real iPhones on the same Wi-Fi: the Local Network
  permission prompt and its refusal (`LocalNetworkAccess`, and `.waiting` with -65570 on a client's
  dial), on a fresh install of the new phone and on an old phone that never made a LAN connection, a hotspot, and a VPN's interface left out of the addresses (see Device transfer); the
  simulator enforces none of them.
- Register `com.nyx.nyxchat.ShareExtension` with the Apple team and add it to the group
  `group.com.nyx.nyxchat`: the share extension runs on the simulator only until then, as the
  notification service extension does.
- Run the share extension's device checklist: a photo and a video from Photos (and a large one, for
  the extension's memory, which iOS caps at about 120 MiB), a PDF and a text file from Files, a page
  from Safari (a link, arriving as text), selected text, a voice memo, and 11 items (the rule shows
  Nyx for none of them); then the `.complete` protection (a share staged while the phone is
  locked cannot be read until the first unlock after the staging is read by the app) and that Nyx
  is in the share sheet at all for each of those.

## Test audit

`scripts/parity/audit.py` lists every test class of nyx-android's `app/src/test` and
`app/src/androidTest` against the iOS tests: the suites that port it (named after it, or naming it
in their doc comment in a sentence that says they port it, "The port of", "Ported from", or with
a test under one of its case names; a doc that only mentions the class ports nothing), "not
portable" with the reason this document gives for the whole class (a reason about one of its
cases leaves the class to its ports), or MISSING. Run it
again after porting a test; `--check` fails while the table is out of date, `--missing` prints
the classes left.

### Android test classes not portable

Beyond the ones the sections above give as not portable or not ported:

- `ShareIntakeTest`: the exported share activity's intake, with its launch flags and its read grant;
  iOS has no activity, and the share arrives through the extension and `StagedShareIntake` (see
  Platform differences, Share to Nyx, and Not ported in the share port).
- `SecureDialogWindowAppearanceTest`: the secure dialog's own window and its system bars; iOS draws
  the security warning in the app's hierarchy, where the root's theme reaches it (see Platform
  differences, Light mode).
- `NotificationAccentTest`: the accent colour of an Android notification; an iOS notification has
  none.
- `NoPersonalizedLearningTest`: iOS has no request that keeps the keyboard from learning a plain
  text field (see Platform differences, Whistle keyboards).
- `Media3LogsTest`: Media3's log lines; iOS has no Media3 (see Platform differences, Video
  transcode tests).
- `NotificationChannelRegistryTest`: iOS has no notification channels (see Push, Channels).
- `SniffFixtureGenerator`: its one test writes `sniff_fixture.json` when `NYX_SNIFF_FIXTURE_OUT`
  names a file; the fixture is nyx-android's and is copied, never written from iOS, and
  `SniffFixtureTests` checks it is exactly what the ported generator writes.
- `TransferLoopbackTest`: it runs the device-to-device transfer, which iOS has not got (see Data,
  the backup and transfer half of `5061e4c`).
- `BlobFixtureGenerator`: its one test writes the `nyx-blob-1` vectors when
  `NYX_BLOB_FIXTURE_OUT` names a file; the fixture is nyx-android's and is copied, never written
  from iOS, and `BlobFixtureTests` checks the Swift implementation against it.
- `BiometricKeyWrapDeviceTest`: it needs the Android Keystore's biometric-bound key; the iOS
  Keychain item behind `.biometryCurrentSet` has the real-device checks under Keys.
- `KeyVaultTimingProbeDeviceTest`: it times the vault's unlock on a device; the iOS unlock's time
  is one of the real-device checks under Keys.
- `SessionOpenHelperDeviceTest`: it needs SQLCipher over Android's open helper on a device; the
  iOS lock and unlock of the database run on the simulator (`NyxDatabaseLockTests`,
  `SessionOpenTests`), and the real-device checks under Keys cover the rest.
- `DatabaseEncryptionHelperTest`: iOS has no `DatabaseEncryptionHelper`; the database passphrase
  is one of the vault's keys, which the key gate hands out (see Keys).
- `OldInstallProbeImplTest`: iOS has no probe of an old install's Keystore aliases, as nothing is
  installed from before the vault; `InstallReset` runs before the container (see Keys, Uninstall).
- `WipeMarkerImplTest`: iOS has no wipe marker, as the reset runs before anything is built and
  needs no restart; its one file is `InstallReset`'s install marker (see Keys, Uninstall).
- `OpenNoteToSelfUseCaseTest`: a mock of the repository that checks the use case calls it once;
  iOS tests the find-or-create itself, over the real tables (`MessageRepositoryImplNoteToSelfTests`).
- `AndroidScheduledSendAlarmTest`, `ScheduledSendWakeTest`: they test the exact alarm and the
  receiver and worker it wakes; iOS has neither (see Platform differences, Scheduled send).
- `PhraseClipboardTest`: it tests the clip `PhraseClipboard` marks sensitive and clears after a
  minute unless something else was copied since; iOS writes the phrase with `SensitivePasteboard`,
  which sets the expiry and `localOnly` and leaves the clearing to the system
  (`SensitivePasteboardTests`).
- `PhraseGridUiTest`: it measures every text of the grid in Compose at six widths and font scales;
  `PhraseGrid` takes the first of three, two or one columns that fits (`ViewThatFits`, which
  measures the words), and the simulator's layout is not read by a unit test.

### Not ported in the whistle 2.0 port

The cases of the whistle 2.0 commits that have no iOS test, each with its reason (the classes
themselves are ported):

- `PeerDidTest`'s `accepts the real FIXED_MEDIATOR_DID`: it reads `BuildConfig.FIXED_MEDIATOR_DID`,
  which a build writes from `Config/Mediator.xcconfig`; the check that a mediator DID of the real
  shape passes is `accepts a thread DID in did-peer's encoding routed through the mediator`.
- `InviteLinkCodecTest`'s fixture change of `d4c2496` (its service takes the fixture
  `MEDIATOR_DID` in place of `BuildConfig.FIXED_MEDIATOR_DID`): ported with the codec; its tests
  take the fixture's `MEDIATOR_DID` (`PeerDIDTests.mediatorDID`) and not the build's.
- `WhistleRepositoryImplTest`'s two mediator-origin cases and its two `received_at` cases (see
  Data, Directory and whistle repositories).

### Not ported in the invite link port

The cases of the invite link commits (`cb05821`, `49bc5af`, `1b4ce8c`, `4a3743f`, `d4c2496`) that
have no iOS test, each with its reason (the classes themselves are ported, and `eb08768`, Share to
Nyx, has its own list, Not ported in the share port):

- `InviteLinkActivityTest` (and its Hilt module `InviteLinkActivityHiltModule`): the exported
  activity run for real. iOS has no activity; `InviteLinkEntryTests` runs the entry the Universal
  Link goes through, and `AppBundleTests` the entitlement.
- `MergedManifestTest`'s `only the invite link entry point takes a VIEW link, verified, on one
  exact host and path, and it stays out of the recents`: the manifest has no iOS counterpart, so
  `AppBundleTests` checks the entitlements instead (`the app opens an https link of the invite
  host only, and has no URL scheme of its own`): one `applinks:` domain, the codec's host, and
  no `CFBundleURLTypes`.
- `QrGenerateInviteShareTest`'s `the exporter writes the PNG into the export directory and tracks
  it` and `sharing the image puts its URI in the state until it is handled`: the sheet takes the
  PNG as data and writes no file into the export directory, so no URI waits in the state; the
  state holds the PNG until the sheet is handled. The image use case's case and the share text are
  ported.
- `QrScanViewModelTest`'s `scanning with no mediator origin configured generates no DID and
  reports it`: iOS has a literal mediator endpoint, so there is no origin that can be missing.
- `StartQrScanningUseCaseTest`'s `invoke returns an error when the repository throws` and
  `invoke rethrows a cancellation instead of reporting an error`: the iOS repository's
  `startScanning()` answers a stream and cannot throw. `invoke returns the scan results flow` is
  `starting hands on the repository's stream, which says scanning has started`. The cancellation
  cases that `4a3743f` adds for `CheckCameraHardwareUseCaseTest`,
  `GetCameraPermissionStateUseCaseTest` and `ValidateConnectionCodeUseCaseTest` are their
  `a cancelled ... is thrown on` cases.
- `MlKitQrImageReaderTest`'s `a URI that does not open is unreadable and binds nothing`: the photo
  picker hands over bytes, not a URI; a photo it cannot load is `onImageLoadFailed()`
  (`a photo the picker cannot load is an unreadable image`).
- `PeerDidTest`: ported with the whistle 2.0 port (`PeerDIDTests`).

### Not ported in the share port

The cases of `eb08768` (Share to Nyx) with no iOS test, each with its reason (the classes that
carry them are ported; `PendingShareStoreTest`, `FilterShareTargetsUseCaseTest`,
`ShareTargetViewModelTest`, `ShareTargetContentUiTest` (as the screen-model tests of
`ShareTargetScreenModelTests`), the shared-in cases of `ChatViewModelAttachmentsTest` and
`ChatViewModelWhistleAttachmentsTest`, and the four share cases of `NavigationInviteGateTest` are
ported case for case):

- `ShareIntentParserTest`'s cases about an Android intent: `should fall back to the intent's type
  when the provider names none`, `should refuse URIs that are not content, whatever else they look
  like`, `should refuse the app's own providers and their sub-authorities`, `should refuse a URI
  that names another user's provider`, `should refuse a URI with no authority or an oversized one`,
  `should refuse a stream this process holds no read grant for`, `should refuse a stream whose check
  throws`, `should refuse an authority the app's own package declares a provider for, whatever its
  name`, `should ignore ClipData and extras other than the stream and the text`, `should ignore a
  stream of the wrong type instead of failing` and `should ignore a list of the wrong element type
  instead of failing`: iOS has no intent, no content URI, no authority and no read grant. The
  extension takes bytes from a provider's file representation only, and the manifest it writes is
  validated by the app (`ShareInboxTests`). `should refuse file URIs` is `a provider that registers
  only a file URL is dropped`; the others are `ShareIntentParserTests` under the Android names.
- `ShareIntake`'s own cases, which `ShareIntakeTest` holds: a share parked on a device that is set
  up, none made when it is not, or when the check fails, and the launch flags. Their iOS forms are
  `StagedShareIntakeTests`: a staged share is taken once and offered with its files as the app's own
  picks, and with no signed-in session nothing is taken and the share stays for later. The check
  that fails is not a thing (`isFullyAuthenticated()` cannot throw).
- `MergedManifestTest`'s `only the share entry point takes SEND, and it keeps no history and stays
  out of the recents`: the manifest has no iOS counterpart; `ShareExtensionKeyFreeTests` checks the
  extension point (`com.apple.share-services`), the activation rule (a dictionary that counts),
  that the app has no document types and no URL scheme, and that the appex is embedded in the app.

### Not ported in the chat window port

The Android tests of `dca5556`, `a707859`, `e337b65`, `672f8d5`, `abb2d93`, `1d8e928` and
`51c9826` with no iOS test, each with its reason (the classes that carry them are otherwise
ported):

- `MessageDaoWindowTest`: `count is per conversation` is gone from Android too (`e337b65`). The
  others are ported in `MessageStoreWindowTests`, the two `getSearchablePage` cases and
  `existing ids names the quoted originals that are stored in this conversation` among them.
- `ChatViewModelTest`: `a quote of an original older than the window can be tapped and jumps
  to it, a deleted one cannot` and the `olderQuotedIds` cases are ported in
  `ChatViewModelReplyTests`; the three search cases of the window commits (`search finds matches
  older than the window and scrolls to the newest one after loading it`, `search reads a long
  history in pages and keeps only the matches`, `a status change inside the window does not scan
  the history again, a new message does`) are ported in `ChatViewModelWindowTests`. The jump itself is ported (`jumping to a message in the window...`, `...older than the
  window...`, `...deleted...`) in `ChatViewModelWindowTests`.
- `ChatRowsTest`: `an original older than the window is tappable, a deleted one is not` is
  ported in `ChatRowsTests`.
- `TransferLoopbackTest` (`e337b65`): ported with the transfer transport (`TransferLoopbackTests`).
- `MigrationTest` and `MigrationPolicyTest` (`a707859`, `e337b65`) test the migration to the
  window index: iOS has the squashed schema with the index
  `index_messages_conversation_id_timestamp_id` (`SchemaParityTests`,
  `MessageStoreWindowTests`' `the window query reads the composite index and sorts nothing`),
  and no migration.
- `ChatWindowTestSupport.windowFlowOf` of `dca5556` is a helper; `FakeMessageRepository` answers
  the window from a stubbed history.
- `672f8d5` (the jump button), `abb2d93` (Send keeps the keyboard up) and `1d8e928` (14.5 sp) add
  no Android test; iOS's own are `ChatListWindowingTests` (the away rule and the tally) and
  `TokenParityTests` (the text size and the bubble matching the composer).

### Not ported in the glass and layout port

The cases of the commits that carry the accent gradient, the frosted glass and the layout fixes
(`cfc824d` to `709f3d2`) that have no iOS test, each with its reason (the classes themselves are
ported; the ported cases are in the suites named under Platform differences, Haze and Keypad
layout):

- `ModalHazeTest`'s `should blur behind the language modal` and `should blur behind the info modal
  only while it is visible`: they count the areas a modal's backdrop registers on a `HazeState`.
  iOS's modals draw no blur and take no such state; the screen that places one blurs its content
  (`ModalBlur`), which the three `SettingsModalHazeTest` cases and `OrgDetailHazeTest`'s one read
  from the state flag the screen blurs by. Its `should blur behind the security warning, medium
  and high risk alike` is `AppRootBlurTests`.
- `SettingsModalHazeTest`: its three cases, under their names, in `SettingsScreenModelTests`; they
  read `SettingsUiState.isAnyModalVisible` where Android's compose `SettingsScreen` over its view
  model and reads the registered areas.
- `OrgDetailHazeTest`'s one case, under its name, in `WhistleScreenModelTests`, over
  `OrgDetailUiState.isModalVisible`.
- `PinKeyboardTest`: its five cases, under their names, in `PinKeypadMetricsTests`.
- `PinSetupContentUiTest` and `PinEntryBodyUiTest`: their cases are `PinEntryBodyTests`' `should not
  move or resize the keypad as a status line or an error comes and goes` and `PinKeypadLayoutTests`'
  `on a short height every key stays a circle of one size, not below the touch target`, which test
  the keypad's layout on its own and the body's column over a hosted view, `LayoutHost`, in place
  of the whole screen, whose title, back button and animations add nothing to the layout rule.
- `ChatMenuMuteUiTest`: its two cases, under their names, in `ComponentModelTests`, over the
  menu's `entries` and `select`, as `LeaveGroupUiTest`'s are.
- The send and voice buttons' frost of `8bfdfee` is ported (`ChatComposer`, `VoiceRecordButton`):
  see Haze, in Platform differences.

### Not ported in the swipe to reply port

The Android tests of `863b0b0` and `f5a0cfa`, and the quote parts of the window commits, with no
iOS test, each with its reason (the classes that carry them are otherwise ported):

- `SwipeToReplyUiTest` (Compose, Robolectric): its drag cases are `SwipeToReplyTests` on
  `SwipeToReplyDrag`, the gesture's state machine, with the touches fed in one by one; the cases
  that read Compose's semantics tree (`should put the Reply action on the focusable merged node of
  a text row`, `should keep the tiles of a media row focusable and put the action on the bubble's
  own node`, `should leave a drag that starts on a child taking the press to that child`, `should
  reply to a swipe that starts on a tile, and still open the tile on a tap`) have no tree to read
  on iOS: the row's `accessibilityAction(named:)` and container, and a drag in a simultaneous
  gesture beside the child's own tap, are the SwiftUI shapes of them, which `ReplyUITests` drove
  on the running app for a text row, and no gate runs it now.
- `MigrationTest` and `MigrationPolicyTest`: iOS has the squashed schema and no migration, with
  `reply_quote` already in it.

### Not ported in the error text port

The cases of `04652f8`, `9493796` and `20a8474` that have no iOS test of their own, each with its
reason (the classes are ported, and the cases below are their other tests under their own names):

- `LogCapture` (`util/LogCapture.kt`), the helper that reads `ShadowLog`: iOS tests read a
  `RecordingLogSink`, and "no throwable on the line" is the guard's ban on `error:`
  (`LogPrivacyGuardTests`), where Android checks each line.
- `NaviaManagerTest`'s `assertNoCauseAttached`: `NaviaInitializationError` has no cause to attach,
  and the tests read its stored properties (`Mirror`) to say it holds the message alone.
- `GroupRepositoryImplErrorTextTest`'s `assertNull(failure.cause)`: the failure's cause is the
  `GroupFailure` itself on iOS (see Platform differences, Error text); the tests say the Navia
  error and its text are in neither the message nor the cause.
- `WebSocketManagerConnectionTest`'s `a socket failure is logged by type only, never its text`:
  OkHttp's failure carries an `IOException`; the iOS transport hands the manager a reason it has
  already cut to a step, a domain and a code (`URLSessionWebSocketTransport.reason(of:doing:)`),
  so the manager's test feeds it the reason of such an error.
- `IncomingGroupMessageHandlerTest`'s two cases with a `SQLiteConstraintException`: the iOS
  repository answers an `AppError`, so the failing write is a `DatabaseError`, named by its kind.
- `ProcessIncomingInvitationUseCaseTest` and `ProcessInviteAcceptUseCaseTest`'s `JSONException`:
  the iOS parser throws `JSONError`.

### Not ported in the ratchet resend port

The tests of nyx-android's `e7b37cf`, `705fc12`, `0575d3f` and `95cbb51` that have no iOS test of their own, each with its reason (the other cases of those commits are ported under their own names):

- `RatchetDesyncTest`, `RatchetAdversarialTest` and `RatchetBackupTest`, with their helpers `RatchetPeersHarness` and `FakeRatchetCrypto`: they run two or more app instances over one fake mediator, each with its own database, clock, inbound pipeline and backup importer. iOS has no such harness (`RatchetPeer` is one side of a pair, over the real service and a fake directory), and building one is its own port. What they pin that iOS tests now: the `have_until` of a restore is the archive's reach (`BackupArchiveTests`, `StoreRatchetPeerDirectoryTests`), a resend covers an undelivered message whatever its age and a delivered one only past it (`MessageRepositoryImplRatchetTests`, `MessageRepositoryImplRecipientDeliveryTests`), a resend carries the message's own time (`InboundReceivedAtTests`, `RatchetSealerTests`), and an `init` flood costs one hello each and one resend (`RatchetSessionsImplTests`).
- `MessageDaoTest`'s Room-specific cases of `getOwnMessagesSince` and `getRecipientRowsSince`: the queries are ported to `MessageStoreResendTests` with the two bounds, over a real database.
- `TransferStoreTest`'s case of `failMessage` that pulls a failed scheduled send's time back to now: iOS has no scheduled send (see Disappearing messages), so `TransferStore.failMessage` has no scheduled path. The fold half of the same change (a writer keeps the conversation and time of the row it read) is covered by `TransferStoreTests` and `DownloadStoreTests`, which assert both columns after a fold.
- `MessageRepositoryImplSendOrderTest`, `MessageRepositoryImplWhistleTest` and `RecipientRowStubs`'s stubs of `stampLifetime`: Mockito stubs of a DAO; the iOS tests run over a real database, where the stamp is a statement.
- `WebSocketInitializerReadvertiseTest`'s wiring of the daily pass: the connection's task cancels `readvertiseUntilCancelled()`, which the use case's own tests (`ReadvertiseReceiveDidsUseCaseTests`) cancel the same way.

### Checklist

<!-- parity-audit:begin (scripts/parity/audit.py writes this table) -->

849 Android test classes: 570 ported, 64 not portable, 215 missing.

| Feature | Android test class | Source set | iOS |
|---|---|---|---|
| F0 | AppearanceSetupScreenTest | test | AppearanceSetupScreenTests |
| F0 | AppearanceStringsTest | test | AppearanceStringsTests |
| F0 | ButtonSizeTest | test | ButtonSizeTests |
| F0 | MessageTextScaleTest | test | MessageTextScaleTests |
| F0 | NoLiteralColorsTest | test | NoLiteralColorsTests |
| F0 | NyxColorsTest | test | NyxPaletteTests |
| F0 | OwnMessageColoursTest | test | OwnMessageColoursTests |
| F0 | SearchHighlightRatchetTest | test | MISSING |
| F0 | SplashColoursTest | test | LaunchScreenTests |
| F0 | ThemeApplicationTest | test | ThemeApplicationTests |
| F0 | ThemeChoiceCardsUiTest | test | AppearanceSetupScreenTests |
| F0 | ThemeModeBackupTest | test | BackupPrefsTests |
| F0 | ThemeModeStoreTest | test | ThemeModeTests |
| F0 | ThemeModeTest | test | ThemeModeTests |
| F0 | ThemeModeUseCasesTest | test | AppearanceViewModelTests |
| F0.1 | ButtonHeightsTest | test | MISSING |
| F0.1 | ChatItemDraftTest | test | MISSING |
| F0.1 | ChatItemNoteToSelfTest | test | ChatItemModelConversationTests |
| F0.1 | ChatItemSelectionTest | test | ChatItemSelectionTests |
| F0.1 | ChatMenuCallsUiTest | test | MISSING |
| F0.1 | ChatMenuMediaUiTest | test | MISSING |
| F0.1 | ChatMenuMuteUiTest | test | ChatMenuMuteUiTests |
| F0.1 | ChatMenuSearchUiTest | test | ChatMenuSearchUiTests |
| F0.1 | ContactSearchUiTest | test | MISSING |
| F0.1 | CreateGroupModalTest | test | CreateGroupModalTests |
| F0.1 | ErrorStateUiTest | test | MISSING |
| F0.1 | FilterChipRowTest | test | MISSING |
| F0.1 | GlassAvatarFrameTest | test | MISSING |
| F0.1 | GlassSceneTest | test | MISSING |
| F0.1 | ModalConfirmButtonRatchetTest | test | MISSING |
| F0.1 | ModalHazeTest | test | AppRootBlurTests |
| F0.1 | NavPillTargetTest | test | NavPillTargetTests |
| F0.1 | NoPersonalizedLearningTest | test | not portable: iOS has no request that keeps the keyboard from learning a plain text field (see Platform differences, Whistle keyboards). |
| F0.1 | OrgInitialsTest | test | OrgInitialsTests |
| F0.1 | PinEntryBodyUiTest | test | MISSING |
| F0.1 | PinIndicatorsTest | test | PinIndicatorsTests |
| F0.1 | PinKeyboardTest | test | PinKeyboardTests, PinKeypadMetricsTests |
| F0.1 | SelectionMarkTest | test | SelectionMarkTests |
| F0.1 | SensitiveClipTest | test | MISSING |
| F0.1 | SitePageLinkTest | test | MISSING |
| F0.1 | TextFieldRatchetTest | test | MISSING |
| F1 | AboutYouViewModelTest | test | AboutYouViewModelTests |
| F1 | AvatarRepositoryImplTest | test | AvatarRepositoryImplTests |
| F1 | BiometricsViewModelTest | test | BiometricsViewModelTests |
| F1 | CompleteOnboardingUseCaseTest | test | CompleteOnboardingUseCaseTests |
| F1 | ErrorMessageConverterTest | test | ErrorMessageConverterTests, ValidationRulesTests |
| F1 | GenerateAvatarUseCaseTest | test | GenerateAvatarUseCaseTests |
| F1 | GetStartDestinationUseCaseTest | test | GetStartDestinationUseCaseTests |
| F1 | NavigationTest | androidTest | NavigationTests |
| F1 | NavigationViewModelTest | test | NavigationViewModelTests |
| F1 | PinSetupContentUiTest | test | MISSING |
| F1 | PinSetupViewModelTest | test | PinSetupViewModelTests |
| F1 | PostPinRouteViewModelTest | test | PostPinRouteViewModelTests |
| F1 | SaveUserProfileUseCaseTest | test | SaveUserProfileUseCaseTests |
| F1 | SecurityFeatureCarouselTest | test | MISSING |
| F1 | UserRepositoryImplTest | test | UserRepositoryImplTests |
| F1 | WelcomeLayoutUiTest | test | MISSING |
| F1 | WelcomeRestoreViewModelTest | test | WelcomeRestoreViewModelTests |
| F1 | WelcomeViewModelSetupTest | test | WelcomeViewModelSetupTests |
| F2 | AcknowledgeDeviceIntegrityRiskUseCaseTest | test | SecurityUseCaseTests |
| F2 | AndroidAppLockAlarmTest | test | MISSING |
| F2 | AndroidDeviceTracesTest | test | MISSING |
| F2 | AndroidKeystorePinMacKeyDeviceTest | androidTest | MISSING |
| F2 | AndroidKeystorePinMacKeyTest | test | MISSING |
| F2 | AndroidPresenceAlarmTest | test | MISSING |
| F2 | AppIntegrityCheckerTest | test | AppIntegrityCheckerTests |
| F2 | AppLockDeadlineTest | test | AppLockDeadlineTests |
| F2 | AppLockObserverTest | test | AppLockObserverTests |
| F2 | AppLockPolicyTest | test | AppLockPolicyTests |
| F2 | AppLockTimeoutTest | test | AppLockTimeoutTests |
| F2 | AppViewModelTest | test | SecurityWarningViewModelTests |
| F2 | AuthenticationStateManagerTest | test | AuthenticationStateManagerTests |
| F2 | BindingVerdictTest | test | MISSING |
| F2 | BiometricKeyWrapDeviceTest | androidTest | not portable: it needs the Android Keystore's biometric-bound key; the iOS Keychain item behind `.biometryCurrentSet` has the real-device checks under Keys. |
| F2 | BiometricVaultEnrolTest | test | MISSING |
| F2 | BiometricVaultImplTest | test | BiometricVaultImplTests |
| F2 | BlobFixtureGenerator | test | not portable: its one test writes the `nyx-blob-1` vectors when `NYX_BLOB_FIXTURE_OUT` names a file; the fixture is nyx-android's and is copied, never written from iOS, and `BlobFixtureTests` checks the Swift implementation against it. |
| F2 | CertificatePinsTest | test | CertificatePinsTests |
| F2 | ChangePinUseCaseTest | test | SecurityUseCaseTests |
| F2 | CheckDeviceIntegrityUseCaseTest | test | SecurityUseCaseTests |
| F2 | ClearExpiredLockoutUseCaseTest | test | ClearExpiredLockoutUseCaseTests |
| F2 | ClearnetGateTest | test | ClearnetGateTests |
| F2 | DaoFlowEndOnLockTest | test | DaoFlowEndOnLockTests |
| F2 | DatabaseEncryptionHelperTest | test | not portable: iOS has no `DatabaseEncryptionHelper`; the database passphrase is one of the vault's keys, which the key gate hands out (see Keys). |
| F2 | DeviceIntegrityRepositoryImplTest | test | DeviceIntegrityRepositoryImplTests |
| F2 | DuressPinUseCasesTest | test | DuressPinUseCasesTests |
| F2 | DuressWipeTest | test | DuressWipeTests |
| F2 | EnableBiometricsUseCaseTest | test | EnableBiometricsUseCaseTests |
| F2 | FilenameSanitizerTest | test | FilenameSanitizerTests |
| F2 | GetPinAttemptInfoUseCaseTest | test | GetPinAttemptInfoUseCaseTests |
| F2 | HiddenCodeRepositoryImplTest | test | HiddenCodeRepositoryImplTests |
| F2 | HiddenCodeWipeTest | test | MISSING |
| F2 | KeyFreeProcessStartTest | test | KeyFreeProcessStartTests, NSEKeyFreeTests |
| F2 | KeyGateTest | test | KeyGateTests |
| F2 | KeyGateUseTest | test | KeyGateUseTests |
| F2 | KeyVaultCommitTest | test | BiometricVaultImplTests, KeyVaultCommitTests |
| F2 | KeyVaultDestroyTest | test | MISSING |
| F2 | KeyVaultDuressTest | test | KeyVaultDuressTests |
| F2 | KeyVaultFileTest | test | KeyVaultFileTests |
| F2 | KeyVaultHiddenCodeTest | test | KeyVaultHiddenCodeTests |
| F2 | KeyVaultTest | test | BiometricVaultImplTests, KeyVaultTests |
| F2 | KeyVaultTimingProbeDeviceTest | androidTest | not portable: it times the vault's unlock on a device; the iOS unlock's time is one of the real-device checks under Keys. |
| F2 | KeyguardDeviceLockStateTest | test | PasscodeDeviceLockStateTests |
| F2 | LaunchIntentsTest | test | not portable: no intents and no saved instance state |
| F2 | LogInGreetingUiTest | test | MISSING |
| F2 | LogInStringsTest | test | LogInStringsTests |
| F2 | LogInViewModelTest | test | LogInViewModelTests |
| F2 | MainActivityRestoreWiringTest | test | MainActivityRestoreWiringTests |
| F2 | MediatorDialPolicyTest | test | MediatorDialPolicyTests |
| F2 | NavigationEventTest | test | NavigationEventTests |
| F2 | ObserveDeviceIntegrityUseCaseTest | test | SecurityUseCaseTests |
| F2 | PinAttemptManagerTest | test | PinAttemptManagerTests |
| F2 | PinKekTest | test | PinKekTests |
| F2 | PinPolicyTest | test | PinPolicyTests |
| F2 | PinScreensBackTest | test | MISSING |
| F2 | PinStepUpPromptTest | test | PinStepUpPromptTests |
| F2 | PinnedHostGuardTest | test | MISSING |
| F2 | PresenceCheckTest | test | PresenceCheckTests |
| F2 | PresencePolicyTest | test | PresencePolicyTests |
| F2 | PresenceReceiverTest | test | MISSING |
| F2 | ProcessDeathRestoreTest | test | ProcessDeathRestoreTests |
| F2 | ProcessInstanceStateTest | test | not portable: no intents and no saved instance state |
| F2 | RawKeySpecTest | test | MISSING |
| F2 | ResumeWorkViewModelTest | test | MISSING |
| F2 | ScreenSecurityTest | test | MISSING |
| F2 | SecureDialogWindowAppearanceTest | test | not portable: the secure dialog's own window and its system bars; iOS draws the security warning in the app's hierarchy, where the root's theme reaches it (see Platform differences, Light mode). |
| F2 | SecurityRepositoryImplTest | test | GatedPinMacKey, SecurityRepositoryImplTests |
| F2 | SessionOpenHelperDeviceTest | androidTest | not portable: it needs SQLCipher over Android's open helper on a device; the iOS lock and unlock of the database run on the simulator (`NyxDatabaseLockTests`, `SessionOpenTests`), and the real-device checks under Keys cover the rest. |
| F2 | SessionOpenHelperRoomTest | test | NyxDatabaseLockTests |
| F2 | SessionOpenHelperTest | test | NyxDatabaseLockTests |
| F2 | SetupPinUseCaseTest | test | SetupPinUseCaseTests |
| F2 | SniffFixtureGenerator | test | not portable: its one test writes `sniff_fixture.json` when `NYX_SNIFF_FIXTURE_OUT` names a file; the fixture is nyx-android's and is copied, never written from iOS, and `SniffFixtureTests` checks it is exactly what the ported generator writes. |
| F2 | StoredPinAttemptInfoTest | test | StoredPinAttemptInfoTests |
| F2 | TapjackProtectionTest | test | MISSING |
| F2 | UnkeyedPinHashTest | test | UnkeyedPinHashTests |
| F2 | ValidatePinUseCaseTest | test | ValidatePinUseCaseTests |
| F3 | AcceptInvitationUseCaseTest | test | AcceptInvitationUseCaseTests |
| F3 | CheckCameraHardwareUseCaseTest | test | CheckCameraHardwareUseCaseTests |
| F3 | ContactDaoTest | test | ContactStoreTests |
| F3 | ContactDedupeFixtureTest | test | ContactDedupeFixtureTests |
| F3 | ContactInfoViewModelTest | test | ContactInfoViewModelTests |
| F3 | ContactRepositoryImplTest | test | ContactRepositoryImplTests |
| F3 | ContactVerificationFlowTest | test | ContactVerificationRepositoryImplTests |
| F3 | ContactVerificationRepositoryImplTest | test | ContactVerificationRepositoryImplTests |
| F3 | GenerateInviteQrCodeWithRetryUseCaseTest | test | GenerateInviteQrCodeWithRetryUseCaseTests |
| F3 | GeneratePairwiseDidUseCaseTest | test | GeneratePairwiseDidUseCaseTests |
| F3 | GetAllContactsGroupedUseCaseTest | test | GetAllContactsGroupedUseCaseTests |
| F3 | GetCameraPermissionStateUseCaseTest | test | GetCameraPermissionStateUseCaseTests |
| F3 | GetMediatorServiceEndpointUseCaseTest | test | GetMediatorServiceEndpointUseCaseTests |
| F3 | GlobalModalManagerTest | test | GlobalModalManagerTests |
| F3 | IncomingInvitationHandlerTest | test | IncomingInvitationHandlerTests |
| F3 | InviteLinkCodecTest | test | InviteLinkCodecTests |
| F3 | InviteLinkHostWiringTest | test | MISSING |
| F3 | InviteLinkIntakeTest | test | InviteLinkIntakeTests |
| F3 | InviteLinkViewModelTest | test | MISSING |
| F3 | InviteRepositoryImplTest | test | InviteRepositoryImplTests |
| F3 | InviteSlotCodecTest | test | MISSING |
| F3 | NewContactViewModelTest | test | NewContactViewModelTests |
| F3 | PendingInviteStoreTest | test | PendingInviteStoreTests |
| F3 | PendingVerifyLinkStoreTest | test | PendingVerifyLinkStoreTests |
| F3 | ProcessIncomingInvitationUseCaseTest | test | InviteBodyTests, ProcessIncomingInvitationUseCaseTests |
| F3 | ProcessInviteAcceptUseCaseTest | test | ProcessInviteAcceptUseCaseTests |
| F3 | QrCodeGeneratorTest | test | QrCodeGeneratorTests |
| F3 | QrDecodeDegradedTest | androidTest | MISSING |
| F3 | QrGenerateInviteShareTest | test | QrGenerateInviteShareTests |
| F3 | QrGenerateViewModelTest | test | QrGenerateViewModelTests |
| F3 | QrScanErrorTextUiTest | test | MISSING |
| F3 | QrScanRepositoryImplTest | test | QrScanRepositoryImplTests |
| F3 | QrScanViewModelTest | test | QrScanViewModelTests |
| F3 | RecogniseCodeUseCaseTest | test | MISSING |
| F3 | ResumeUnconfirmedInviteAcceptsUseCaseTest | test | ResumeUnconfirmedInviteAcceptsUseCaseTests |
| F3 | ScanVerificationUseCasesTest | test | ScanVerificationUseCasesTests |
| F3 | SendInviteMessageUseCaseTest | test | SendInviteMessageUseCaseTests |
| F3 | StartChatWithSelectedContactsUseCaseTest | test | StartChatWithSelectedContactsUseCaseTests |
| F3 | StartQrScanningUseCaseTest | test | MISSING |
| F3 | ToggleContactSelectionUseCaseTest | test | ToggleContactSelectionUseCaseTests |
| F3 | ValidateConnectionCodeUseCaseTest | test | ValidateConnectionCodeUseCaseTests |
| F3 | VerifyLinkViewModelTest | test | VerifyLinkViewModelTests |
| F3 | WordCodeTest | test | WordCodeTests |
| F3 | WordCodeVectorDeviceTest | androidTest | MISSING |
| F4 | AttachButtonTest | test | AttachButtonTests |
| F4 | AttachSheetTest | test | AttachSheetTests |
| F4 | AttachmentAlbumUiTest | test | AttachmentAlbumUiTests |
| F4 | AttachmentExportControllerTest | test | AttachmentExportControllerTests |
| F4 | AttachmentExportHostTest | test | AttachmentExportHostTests |
| F4 | AttachmentExportUiTest | test | AttachmentExportUiTests |
| F4 | AttachmentPlaybackControllerTest | test | AttachmentPlaybackControllerTests |
| F4 | AttachmentUiTest | test | AttachmentUiTests |
| F4 | AttachmentViewerViewModelTest | test | AttachmentViewerViewModelTests |
| F4 | ChatCallViewModelTest | test | MISSING |
| F4 | ChatHazeSourcesTest | test | ChatHazeSourcesTests |
| F4 | ChatListPreviewTest | test | ChatListPreviewTests |
| F4 | ChatRowsTest | test | ChatRowsTests |
| F4 | ChatRunsTest | test | MISSING |
| F4 | ChatSearchTest | test | ChatSearchTests |
| F4 | ChatUiStateTest | test | ChatUiStateTests |
| F4 | ChatViewModelAttachmentsTest | test | ChatViewModelAttachmentsTests |
| F4 | ChatViewModelTest | test | ChatViewModelLinkPreviewTests, ChatViewModelReplyTests, ChatViewModelScheduleTests, ChatViewModelSearchTests, ChatViewModelTests, ChatViewModelWindowTests |
| F4 | ChatViewModelVoiceNotesTest | test | ChatViewModelVoiceNotesTests |
| F4 | ChatViewModelWhistleAttachmentsTest | test | ChatViewModelWhistleAttachmentsTests |
| F4 | ChatsViewModelErrorTest | test | MISSING |
| F4 | ChatsViewModelSearchTest | test | MISSING |
| F4 | ChatsViewModelTest | test | ChatsViewModelTests |
| F4 | ChatsViewModelUnreadFilterTest | test | MISSING |
| F4 | ComposerKeyboardTest | test | ComposerKeyboardTests |
| F4 | ConversationActionsTest | test | ConversationActionsTests |
| F4 | ConversationDaoTest | test | ConversationStoreTests |
| F4 | ConversationMapperTest | test | ConversationMapperTests |
| F4 | ConversationMediaDaoTest | test | ConversationMediaStoreTests |
| F4 | ConversationMediaRepositoryImplTest | test | ConversationMediaRepositoryImplTests |
| F4 | ConversationMediaScreenUiTest | test | MISSING |
| F4 | ConversationMediaUiTest | test | MISSING |
| F4 | ConversationMediaViewModelTest | test | ConversationMediaViewModelTests |
| F4 | ConversationMuteTest | test | MISSING |
| F4 | ConversationNicknameTest | test | MISSING |
| F4 | ConversationPendingConnectionTest | test | MISSING |
| F4 | ConversationSelectionTest | test | ConversationSelectionTests |
| F4 | CreateConversationUseCaseTest | test | CreateConversationUseCaseTests |
| F4 | DeferredReceiptsTest | test | DeferredReceiptsTests |
| F4 | DeleteConversationUseCaseTest | test | DeleteConversationUseCaseTests |
| F4 | DoubleTapRulesTest | test | MISSING |
| F4 | EdgeToEdgeMediaTest | test | MISSING |
| F4 | EmojiOnlyTest | test | EmojiOnlyTests |
| F4 | EncryptionNoticeUiTest | test | MISSING |
| F4 | ExportConfirmationLinesTest | test | ExportConfirmationLinesTests |
| F4 | FilterConversationsUseCaseTest | test | FilterConversationsUseCaseTests |
| F4 | FloatingDateTest | test | FloatingDateTests |
| F4 | ForwardMessagesUseCaseTest | test | ForwardMessagesUseCaseTests |
| F4 | ForwardPickerViewModelTest | test | ForwardPickerViewModelTests |
| F4 | GetChatMessagesUseCaseTest | test | GetChatMessagesUseCaseTests |
| F4 | GetConversationByIdUseCaseTest | test | GetConversationByIdUseCaseTests |
| F4 | GetConversationForContactUseCaseTest | test | GetConversationForContactUseCaseTests |
| F4 | GetRecentContactsUseCaseTest | test | GetRecentContactsUseCaseTests |
| F4 | IncomingChatMessageHandlerTest | test | IncomingChatMessageHandlerTests |
| F4 | IncomingDeliveredReceiptHandlerTest | test | DeliveredBodyTests, IncomingDeliveredReceiptHandlerTests |
| F4 | JumpToLatestButtonTest | test | JumpToLatestButtonTests |
| F4 | LinkDetectorTest | test | LinkDetectorTests |
| F4 | LinkOpenerTest | test | MISSING |
| F4 | LinkTextUiTest | test | ChatLinksTests |
| F4 | MainViewModelTest | test | MainViewModelTests |
| F4 | MediaBubbleUiTest | test | MISSING |
| F4 | MediaFitTest | test | MediaFitTests |
| F4 | MentionDraftTest | test | MentionDraftTests |
| F4 | MessageControlPinTest | test | MISSING |
| F4 | MessageControlRepositoryImplTest | test | MISSING |
| F4 | MessageDaoTest | test | MessageStoreTests |
| F4 | MessageDaoWindowTest | test | MessageStoreWindowTests |
| F4 | MessageDeletionRepositoryImplTest | test | MessageDeletionRepositoryImplTests |
| F4 | MessageIdTest | test | MessageIdTests |
| F4 | MessageLifetimeRepositoryImplTest | test | MessageLifetimeRepositoryImplTests |
| F4 | MessageMapperTest | test | MessageMapperTests |
| F4 | MessageReactionsViewModelTest | test | MessageReactionsViewModelTests |
| F4 | MessageReminderDaoTest | test | MISSING |
| F4 | MessageRepositoryImplConversationTest | test | MessageRepositoryImplConversationTests |
| F4 | MessageRepositoryImplGroupFanOutTest | test | MessageRepositoryImplGroupFanOutTests |
| F4 | MessageRepositoryImplIncomingTest | test | MessageRepositoryImplIncomingTests |
| F4 | MessageRepositoryImplMarkReadTest | test | MessageRepositoryImplMarkReadTests |
| F4 | MessageRepositoryImplMediatorRefusalTest | test | MISSING |
| F4 | MessageRepositoryImplNoteToSelfTest | test | MessageRepositoryImplNoteToSelfTests |
| F4 | MessageRepositoryImplOutboxTest | test | MessageRepositoryImplLifetimeSendTests, MessageRepositoryImplLinkPreviewTests, MessageRepositoryImplOutboxTests, MessageRepositoryImplRatchetTests, MessageRepositoryImplReplyTests |
| F4 | MessageRepositoryImplPaymentTest | test | MISSING |
| F4 | MessageRepositoryImplReceiptRaceTest | test | MessageRepositoryImplReceiptRaceTests |
| F4 | MessageRepositoryImplReceiptTest | test | MessageRepositoryImplReceiptTests |
| F4 | MessageRepositoryImplRecipientDeliveryTest | test | MessageRepositoryImplLifetimeSendTests, MessageRepositoryImplRatchetTests, MessageRepositoryImplRecipientDeliveryTests |
| F4 | MessageRepositoryImplScheduledTest | test | MessageRepositoryImplScheduledTests |
| F4 | MessageRepositoryImplSearchTest | test | MISSING |
| F4 | MessageRepositoryImplSendOrderTest | test | MessageRepositoryImplSendOrderTests |
| F4 | MessageRepositoryImplSendWritesTest | test | MISSING |
| F4 | MessageRepositoryImplWhistleTest | test | MessageRepositoryImplWhistleTests |
| F4 | MessageSelectionRulesTest | test | MessageSelectionRulesTests |
| F4 | MessageSelectionUiTest | test | MISSING |
| F4 | MessageSelectionViewModelTest | test | MessageSelectionViewModelTests |
| F4 | MessageStringsTest | test | MessageStringsTests |
| F4 | MessageTextSizeStoreTest | test | MISSING |
| F4 | MessageTextTest | test | MessageTextTests |
| F4 | MicrophoneAccessTest | test | MicrophoneAccessTests |
| F4 | MicrophoneRefusalTest | test | MicrophoneRefusalTests |
| F4 | NewChatChooserSheetTest | test | NewChatChooserSheetTests |
| F4 | NextVoiceNoteTest | test | NextVoiceNoteTests |
| F4 | ObserveUnreadCountUseCaseTest | test | ObserveUnreadCountUseCaseTests |
| F4 | OpenNoteToSelfUseCaseTest | test | not portable: a mock of the repository that checks the use case calls it once; iOS tests the find-or-create itself, over the real tables (`MessageRepositoryImplNoteToSelfTests`). |
| F4 | OtherBubbleOpaqueTest | test | MISSING |
| F4 | PendingAttachmentTest | test | MISSING |
| F4 | PendingConnectionUiTest | test | MISSING |
| F4 | PendingStrengthTest | test | MISSING |
| F4 | PendingVoiceNotePlayerUiTest | test | PendingVoiceNotePlayerUiTests |
| F4 | PhotoCaptureControlsTest | test | PhotoCaptureControlsTests |
| F4 | ReactionAndEditRulesTest | test | ReactionAndEditRulesTests |
| F4 | ReactionAndEditUseCasesTest | test | ReactionAndEditUseCasesTests |
| F4 | ReactionFrecencyTest | test | ReactionFrecencyTests |
| F4 | ReactionRowTest | test | MISSING |
| F4 | ReactionUiTest | test | ReactionUiTests |
| F4 | ReactorsSheetTabsTest | test | ReactorsSheetTabsTests |
| F4 | ReplyColoursTest | test | MISSING |
| F4 | ResendMessageUseCaseTest | test | ResendMessageUseCaseTests |
| F4 | RetryFailedMessagesUseCaseTest | test | RetryFailedMessagesUseCaseTests |
| F4 | RunMessageExpiryUseCaseTest | test | RunMessageExpiryUseCaseTests |
| F4 | ScheduleMessageUseCaseTest | test | ScheduledMessageUseCasesTests |
| F4 | ScheduleRulesTest | test | ScheduleRulesTests |
| F4 | ScheduleTextTest | test | ScheduleTextTests |
| F4 | ScheduledMessageUseCasesTest | test | ScheduledMessageUseCasesTests |
| F4 | ScheduledSendCoordinatorTest | test | RunScheduledSendUseCaseTests |
| F4 | ScheduledSendViewModelTest | test | ChatViewModelScheduleTests |
| F4 | SearchConversationsUseCaseTest | test | SearchConversationsUseCaseTests |
| F4 | SearchFieldKeyboardTest | test | MISSING |
| F4 | SearchMessagesUseCaseTest | test | SearchMessagesUseCaseTests |
| F4 | SearchPeopleUseCaseTest | test | SearchPeopleUseCaseTests |
| F4 | SearchTextTest | test | SearchTextTests |
| F4 | SendDueScheduledMessagesUseCaseTest | test | SendDueScheduledMessagesUseCaseTests |
| F4 | SendMessageUseCaseTest | test | SendMessageUseCaseTests |
| F4 | SetConversationBlockedUseCaseTest | test | MISSING |
| F4 | SetConversationMutedUseCaseTest | test | SetConversationMutedUseCaseTests |
| F4 | SwipeToReplyUiTest | test | SwipeToReplyTests |
| F4 | SystemLineTextTest | test | SystemLineTextTests |
| F4 | TextFormattingTest | test | TextFormattingTests |
| F4 | VideoRecordingControllerTest | test | VideoRecordingControllerTests |
| F4 | VoiceBubbleUiTest | test | VoiceBubbleUiTests |
| F4 | VoiceCaptureTest | test | VoiceCaptureTests |
| F4 | VoiceLockPillTest | test | MISSING |
| F4 | VoiceRecordButtonTest | test | VoiceRecordButtonTests |
| F4 | WhistleAttachmentUiTest | test | WhistleAttachmentUiTests |
| F4 | WhistleConfirmationTest | test | WhistleConfirmationTests |
| F4 | WhistleNoticeUiTest | test | MISSING |
| F4 | WhistleVoiceWarningTest | test | MISSING |
| F4.1 | FilterShareTargetsUseCaseTest | test | FilterShareTargetsUseCaseTests |
| F4.1 | PendingShareStoreTest | test | PendingShareStoreTests |
| F4.1 | ShareIntakeTest | test | not portable: the exported share activity's intake, with its launch flags and its read grant; iOS has no activity, and the share arrives through the extension and `StagedShareIntake` (see Platform differences, Share to Nyx, and Not ported in the share port). |
| F4.1 | ShareIntentParserTest | test | ShareIntentParserTests |
| F4.1 | ShareTargetContentUiTest | test | ShareTargetScreenModelTests |
| F4.1 | ShareTargetViewModelTest | test | ShareTargetViewModelTests |
| F5 | AcceptGroupInviteUseCaseTest | test | AcceptGroupInviteUseCaseTests |
| F5 | CreateGroupPictureTest | test | CreateGroupPictureTests |
| F5 | GroupDidMoveTest | test | MISSING |
| F5 | GroupInviteAnswerOutboxDaoTest | test | GroupInviteAnswerOutboxStoreTests |
| F5 | GroupInviteDaoTest | test | GroupInviteStoreTests |
| F5 | GroupLeaveOutboxDaoTest | test | GroupLeaveOutboxStoreTests |
| F5 | GroupMapperTest | test | GroupMapperTests |
| F5 | GroupMemberDaoTest | test | GroupMemberStoreTests |
| F5 | GroupMembersViewModelTest | test | GroupMembersViewModelTests |
| F5 | GroupPendingRemovalDaoTest | test | GroupPendingRemovalStoreTests |
| F5 | GroupRepositoryImplAdvertiseTest | test | GroupRepositoryImplAdvertiseTests |
| F5 | GroupRepositoryImplCancellationTest | test | GroupRepositoryImplCancellationTests |
| F5 | GroupRepositoryImplDuplicateInviteTest | test | GroupRepositoryImplDuplicateInviteTests |
| F5 | GroupRepositoryImplEndedKeysTest | test | GroupRepositoryImplEndedKeysTests |
| F5 | GroupRepositoryImplErrorTextTest | test | GroupRepositoryImplErrorTextTests |
| F5 | GroupRepositoryImplInviteSendTest | test | MISSING |
| F5 | GroupRepositoryImplInviterTest | test | GroupRepositoryImplInviterTests |
| F5 | GroupRepositoryImplKnownMemberAcceptTest | test | GroupRepositoryImplKnownMemberAcceptTests |
| F5 | GroupRepositoryImplLeaveTest | test | GroupRepositoryImplLeaveTests |
| F5 | GroupRepositoryImplMemberLinesTest | test | GroupRepositoryImplMemberLinesTests |
| F5 | GroupRepositoryImplMemberPictureTest | test | MISSING |
| F5 | GroupRepositoryImplMembersTest | test | GroupRepositoryImplMembersTests |
| F5 | GroupRepositoryImplOwnLeaveTest | test | GroupRepositoryImplOwnLeaveTests |
| F5 | GroupRepositoryImplReinviteTest | test | GroupRepositoryImplReinviteTests |
| F5 | GroupRepositoryImplRemoveTest | test | GroupRepositoryImplRemoveTests |
| F5 | GroupRepositoryImplRosterOutboxTest | test | GroupRepositoryImplRosterOutboxTests |
| F5 | GroupRepositoryImplTwoGroupsTest | test | GroupRepositoryImplTwoGroupsTests |
| F5 | GroupRosterOutboxDaoTest | test | GroupRosterOutboxStoreTests |
| F5 | IncomingGroupMessageHandlerTest | test | GroupBodiesTests, IncomingGroupMessageHandlerTests |
| F5 | LeaveGroupUiTest | test | LeaveGroupUiTests |
| F5 | LeaveGroupUseCaseTest | test | LeaveGroupUseCaseTests |
| F5 | NetworkOnlyGroupUseCasesTest | test | NetworkOnlyGroupUseCasesTests |
| F5 | RemoveGroupMemberUiTest | test | RemoveGroupMemberUiTests |
| F5 | RetryPendingGroupFramesUseCaseTest | test | RetryPendingGroupFramesUseCaseTests |
| F5 | SelectableMemberRowUiTest | test | SelectableMemberRowUiTests |
| F6 | AccountSessionPayTest | test | MISSING |
| F6 | DirectoryOverTorOnlyTest | test | MISSING |
| F6 | DirectoryTimestampTest | test | DirectoryTimestampTests |
| F6 | DirectoryTrustAnchorsTest | test | MISSING |
| F6 | Ed25519VerifierTest | test | Ed25519VerifierTests |
| F6 | IncomingWhistleMessageHandlerTest | test | IncomingWhistleMessageHandlerTests |
| F6 | JsonCanonicalizerTest | test | JsonCanonicalizerTests |
| F6 | MailboxChatPinsTest | test | MISSING |
| F6 | MailboxLinksTest | test | MailboxLinksTests |
| F6 | MailboxRegistryGenTest | test | MISSING |
| F6 | MailboxSessionWiringTest | test | MISSING |
| F6 | MediatorOriginTest | test | MediatorOriginTests |
| F6 | OpenWhistleUseCaseTest | test | OpenWhistleUseCaseTests |
| F6 | OrgDetailHazeTest | test | OrgDetailHazeTests |
| F6 | OrgDetailViewModelTest | test | OrgDetailViewModelTests |
| F6 | OrgDirectoryCacheTest | test | OrgDirectoryCacheTests |
| F6 | OrgDirectoryDataSourceTest | test | OrgDirectoryDataSourceTests |
| F6 | OrgDirectoryRepositoryImplTest | test | OrgDirectoryRepositoryImplTests |
| F6 | OrgDirectoryViewModelTest | test | OrgDirectoryViewModelTests |
| F6 | OrgLogoFetcherTest | test | OrgLogoFetcherTests |
| F6 | OrgVerificationTest | test | OrgVerificationTests |
| F6 | ReceiveDidFactoryImplTest | test | ReceiveDidFactoryImplTests |
| F6 | SignedDirectoryVerifierTest | test | SignedDirectoryVerifierTests |
| F6 | StartWhistleViewModelTest | test | StartWhistleViewModelTests |
| F6 | TorDirectoryTransportTest | test | TorDirectoryTransportTests |
| F6 | TorWhistleSocketFactoryTest | test | TorWhistleSocketFactoryTests |
| F6 | WhistleAttachmentsRepositoryImplTest | test | WhistleAttachmentsRepositoryImplTests |
| F6 | WhistleLinkTest | test | MISSING |
| F6 | WhistleLinksTest | test | WhistleLinksTests |
| F6 | WhistleRepositoryImplTest | test | WhistleBodiesTests, WhistleRepositoryImplTests |
| F6 | WhistleThreadLinkUseCaseTest | test | ChatViewModelWhistleLinkTests |
| F6 | WhistlesViewModelTest | test | WhistlesViewModelTests |
| F7 | AnimatedImageSanitizerTest | test | AnimatedImageSanitizerTests |
| F7 | AnimationFrameDecodeTimingTest | test | MISSING |
| F7 | AnimationFramesTest | test | MISSING |
| F7 | AttachmentDaoTest | test | AttachmentStoreTests |
| F7 | AttachmentDescriptorCodecTest | test | AttachmentDescriptorCodecTests, BlobIdTests, CompactJsonSizeTests |
| F7 | AttachmentExportRepositoryImplTest | test | AttachmentExportRepositoryImplTests |
| F7 | AttachmentExporterTest | test | AttachmentExporterTests |
| F7 | AttachmentFileStoreTest | test | AttachmentFileStoreTests |
| F7 | AttachmentImageLoaderTest | test | AttachmentImageLoaderTests |
| F7 | AttachmentMapperTest | test | AttachmentMapperTests |
| F7 | AttachmentPlayerFactoryTest | test | AttachmentPlayerFactoryTests |
| F7 | AttachmentSendAvailabilityTest | test | AttachmentSendAvailabilityTests |
| F7 | AttachmentViewerChromeUiTest | test | MISSING |
| F7 | AudioRecordVoiceSourceTest | test | AudioEngineVoiceSourceTests |
| F7 | AutoDownloadCountsTest | test | AutoDownloadCountsTests |
| F7 | AutoDownloadPolicyTest | test | AutoDownloadPolicyTests |
| F7 | AutoDownloadsTest | test | AutoDownloadsTests |
| F7 | AvatarFetcherTest | test | MISSING |
| F7 | AvatarMakerTest | test | AvatarMakerTests |
| F7 | BlobBucketsTest | test | BlobBucketsTests |
| F7 | BlobCipherTest | test | BlobCipherTests |
| F7 | BlobControlTest | test | BlobControlTests |
| F7 | BlobDataSourceTest | test | BlobDataSourceTests |
| F7 | BlobFixtureTest | test | BlobFixtureTests |
| F7 | BlobHttpClientTest | test | BlobHttpClientTests |
| F7 | BlobUrlPolicyTest | test | BlobUrlPolicyTests |
| F7 | BlobVerifierTest | test | BlobVerifierTests |
| F7 | CameraVideosTest | test | CameraVideosTests |
| F7 | CancelAttachmentDownloadUseCaseTest | test | CancelAttachmentDownloadUseCaseTests |
| F7 | CancelAttachmentSendUseCaseTest | test | CancelAttachmentSendUseCaseTests |
| F7 | CapturedFramesTest | test | CapturedFramesTests, CapturedPhotosTests |
| F7 | ClassifyPickedAttachmentsUseCaseTest | test | ClassifyPickedAttachmentsUseCaseTests |
| F7 | ContainerMetadataGuardMp4Test | test | ContainerMetadataGuardMp4Tests |
| F7 | ContainerMetadataGuardTest | test | ContainerMetadataGuardTests |
| F7 | DecoderProtocolTest | test | DecodeRequestTests |
| F7 | DownloadAttachmentUseCaseTest | test | DownloadAttachmentUseCaseTests |
| F7 | DownloadStoreFoldTest | test | MISSING |
| F7 | DraftPlaybackTest | test | DraftPlaybackTests |
| F7 | ExportAttachmentUseCaseTest | test | ExportAttachmentUseCaseTests |
| F7 | ExportDirectoryTest | test | ExportDirectoryTests |
| F7 | ExportFileProviderTest | test | ExportItemSourceTests |
| F7 | ExportIntentsTest | test | ExportShareSheetTests |
| F7 | ExportPolicyTest | test | ExportPolicyTests |
| F7 | FrameAnimationDrawableTest | test | MISSING |
| F7 | HkdfTest | test | HkdfTests |
| F7 | ImageReencoderDeviceTest | androidTest | ImageReencoderTests |
| F7 | ImageReencoderTest | test | AnimatedImagesTests, ImageReencoderTests |
| F7 | IncomingAttachmentMessageHandlerTest | test | IncomingAttachmentMessageHandlerTests |
| F7 | IncomingAttachmentRepositoryImplTest | test | IncomingAttachmentRepositoryImplTests |
| F7 | IncomingFetchStatusHandlerTest | test | FetchStatusBodyTests, IncomingFetchStatusHandlerTests |
| F7 | IsolatedImageDecoderDecoderTest | test | AttachmentImageDecoderTests |
| F7 | IsolatedImageDecoderDeviceTest | androidTest | IsolatedImageDecoderDeviceTests |
| F7 | IsolatedImageDecoderServiceTest | test | ImageDecodeEngineTests |
| F7 | IsolatedImageDecoderTest | test | HardenedImageDecoderTests |
| F7 | IsolatedProcessTest | test | not portable: no process name to read |
| F7 | ItemDownloaderTest | test | ItemDownloaderTests |
| F7 | ItemPreparerCameraVideoTest | test | ItemPreparerCameraVideoTests |
| F7 | ItemPreparerCapturedFrameTest | test | ItemPreparerCapturedFrameTests |
| F7 | ItemPreparerImageTest | test | ItemPreparerImageTests |
| F7 | ItemPreparerTest | test | ItemPreparerTests |
| F7 | ItemPreparerVideoTest | test | ItemPreparerVideoTests |
| F7 | ItemUploaderTest | test | ItemUploaderTests |
| F7 | Media3LogsTest | test | not portable: Media3's log lines; iOS has no Media3 (see Platform differences, Video transcode tests). |
| F7 | MediaCodecVoiceEncoderTest | test | AudioConverterVoiceEncoderTests |
| F7 | MediaEncodingsTest | test | MediaEncodingsTests |
| F7 | MediaSnifferTest | test | JpegFrameTests, MediaSnifferTests |
| F7 | MessageRepositoryImplAttachmentTest | test | MessageRepositoryImplAttachmentTests, RoomOutgoingAttachmentsTests |
| F7 | Mp4MoovFirstTest | test | Mp4MoovFirstTests |
| F7 | NyxAttachmentFetcherTest | test | NyxAttachmentFetcherTests |
| F7 | ObserveAttachmentSendFailuresUseCaseTest | test | ObserveAttachmentSendFailuresUseCaseTests |
| F7 | ObserveConversationMediaUseCaseTest | test | ObserveConversationMediaUseCaseTests |
| F7 | OutgoingAttachmentRepositoryImplTest | test | OutgoingAttachmentRepositoryImplTests |
| F7 | PeerFeaturesCodecTest | test | PeerFeaturesCodecTests |
| F7 | PhotoEditExportTest | test | MISSING |
| F7 | PickedSourceInspectorTest | test | PickedSourceInspectorTests |
| F7 | PixelBlurTest | test | MISSING |
| F7 | PlatformTransferSchedulerTest | test | PlatformTransferSchedulerTests |
| F7 | PrepareServiceTest | test | PrepareServiceTests |
| F7 | RoutedBlobTransfersTest | test | RoutedBlobTransfersTests |
| F7 | SavedDocumentsTest | test | SavedDocumentsTests |
| F7 | SendAttachmentsUseCaseTest | test | SendAttachmentsUseCaseTests |
| F7 | SniffFixtureTest | test | SniffFixtureTests |
| F7 | ThumbnailerTest | test | ThumbnailerTests |
| F7 | TorBlobTransfersTest | test | TorBlobTransfersTests |
| F7 | TorWhistleBlobLanesTest | test | TorWhistleBlobLanesTests |
| F7 | TransferJobTest | test | TransferJobTests |
| F7 | TransferManagerTest | test | TransferManagerTests |
| F7 | TransferRunnerTest | test | TransferRunnerTests |
| F7 | TransferStoreTest | test | TransferStoreTests |
| F7 | TransformerVideoTranscoderTest | test | AVFoundationVideoTranscoderTests |
| F7 | UserTransferJobServiceTest | test | UserTransferJobServiceTests |
| F7 | ViewOnceScreenGuardTest | test | ViewOnceScreenGuardTests |
| F7 | ViewerChatRequestsTest | test | ViewerChatRequestsTests |
| F7 | VoiceDraftsTest | test | VoiceDraftsTests |
| F7 | VoiceRecorderTest | test | VoiceRecorderTests |
| F7 | VoiceRecordingRepositoryImplTest | test | VoiceRecordingRepositoryImplTests |
| F7 | VoiceWaveformTest | test | VoiceWaveformTests |
| F7 | WhistleAttachmentWarningTest | test | WhistleAttachmentWarningTests |
| F7 | WhistleBlobControlTest | test | WhistleBlobControlTests |
| F7 | WhistleBlobDeletesTest | test | WhistleBlobDeletesTests |
| F7 | WhistleTransfersTest | test | WhistleTransfersTests |
| F8 | AndroidPushKeystoreTest | test | PushKeyKeychainTests |
| F8 | BackgroundDeliveryAvailabilityTest | test | MISSING |
| F8 | BackgroundDeliverySettingRepositoryImplTest | test | MISSING |
| F8 | ClearIncomingNotificationsUseCaseTest | test | ClearIncomingNotificationsUseCaseTests, NotificationUseCaseTests |
| F8 | ConnectorUnifiedPushGatewayTest | test | MISSING |
| F8 | IncomingNotifierCallersTest | test | IncomingNotifierCallersTests |
| F8 | NoFirebaseBeforePinTest | test | NoFirebaseBeforePinTests |
| F8 | NotificationAccentTest | test | not portable: the accent colour of an Android notification; an iOS notification has none. |
| F8 | NotificationAccessRepositoryImplTest | test | NotificationAccessRepositoryImplTests |
| F8 | NotificationChannelRegistryTest | test | not portable: iOS has no notification channels (see Push, Channels). |
| F8 | NotificationIntentsTest | test | NotificationIntentsTests |
| F8 | NotificationKindsTest | test | MISSING |
| F8 | NotificationPermissionRequesterTest | test | NotificationPermissionRequesterTests |
| F8 | NotificationRouteHandlerTest | test | NotificationRouteHandlerTests |
| F8 | NotificationTapNavigationTest | test | NotificationTapNavigationTests |
| F8 | PushRegistrarTest | test | PushRegistrarTests |
| F8 | PushRegistrarUnifiedPushTest | test | MISSING |
| F8 | PushStateStoreTest | test | PushStateStoreTests |
| F8 | PushTokensTest | test | PushTokensTests |
| F8 | PushWakeHandlerTest | test | PushWakeHandlerTests |
| F8 | RequestNotificationPermissionUseCaseTest | test | NotificationUseCaseTests |
| F8 | SystemIncomingNotifierTest | test | SystemIncomingNotifierTests |
| F8 | SystemReminderNotifierTest | test | MISSING |
| F8 | WakeNotifierCallersTest | test | WakeNotifierCallersTests |
| F8 | WakePayloadTest | test | WakePayloadTests |
| F9 | AckResultTest | test | MISSING |
| F9 | AckTrackerTest | test | AckTrackerTests |
| F9 | BlockedInboundTest | test | MISSING |
| F9 | ConnectWebSocketUseCaseTest | test | ConnectWebSocketUseCaseTests |
| F9 | ControlCorrelatorTest | test | ControlCorrelatorTests |
| F9 | DisconnectWebSocketUseCaseTest | test | DisconnectWebSocketUseCaseTests |
| F9 | FixedUserAgentInterceptorTest | test | MISSING |
| F9 | FrameDigestTest | test | FrameDigestTests |
| F9 | FrameTooLargeExceptionTest | test | FrameTooLargeTests |
| F9 | GetServerDidUseCaseTest | test | GetServerDidUseCaseTests |
| F9 | InboundMessageJsonTest | test | InboundBodySizeTests, InboundMessageJsonTests |
| F9 | InboxJournalDaoTest | test | MISSING |
| F9 | InviteAcceptMessageOrderingTest | test | InviteAcceptMessageOrderingTests |
| F9 | LoggingInterceptorTest | test | MISSING |
| F9 | MainSocketDemandTest | test | MainSocketDemandTests |
| F9 | MediatorAuthAdvertiserAttributesTest | test | MediatorAuthAdvertiserAttributesTests, MediatorPlaintextTests |
| F9 | MediatorAuthAdvertiserTest | test | MediatorAuthAdvertiserTests |
| F9 | MediatorControlClientTest | test | MediatorControlClientTests, MediatorPlaintextTests |
| F9 | MediatorDidRepositoryImplTest | test | MISSING |
| F9 | MediatorDirectFrameTest | test | MediatorDirectFrameTests |
| F9 | MediatorEnvelopeTest | test | MediatorEnvelopeTests |
| F9 | MediatorHealthProbeTest | test | MediatorHealthProbeTests |
| F9 | MediatorRoutingRepositoryImplTest | test | MediatorRoutingRepositoryImplTests |
| F9 | MediatorSocketDialerTest | test | MISSING |
| F9 | NaviaControlWirePaymentTest | test | NaviaControlWirePaymentTests |
| F9 | NaviaInitializerTest | test | NaviaInitializerTests |
| F9 | NaviaManagerTest | test | NaviaManagerRatchetTests, NaviaManagerTests, NaviaManagerWhistleTests |
| F9 | NaviaRepositoryImplTest | test | NaviaRepositoryImplTests |
| F9 | NetworkConnectivityRepositoryImplTest | test | NetworkConnectivityRepositoryImplTests |
| F9 | ObserveConnectionIndicatorUseCaseTest | test | ObserveConnectionIndicatorUseCaseTests |
| F9 | OnionDnsRatchetTest | test | OnionNameRefusalTests |
| F9 | ReadvertiseClosingAndWakeTest | test | ReadvertiseClosingAndWakeTests |
| F9 | ReadvertiseReceiveDidsUseCaseTest | test | ReadvertiseReceiveDidsUseCaseTests |
| F9 | ReceiveDidAttributesReaderTest | test | ReceiveDidAttributesReaderTests |
| F9 | RequireConnectionUseCaseTest | test | RequireConnectionUseCaseTests |
| F9 | SettleMainSocketUseCaseTest | test | MISSING |
| F9 | UnpackAttemptsTest | test | UnpackAttemptsTests |
| F9 | WebSocketInitializerOutboxSweepTest | test | WebSocketInitializerOutboxSweepTests |
| F9 | WebSocketInitializerPushRegistrationTest | test | WebSocketInitializerPushRegistrationTests |
| F9 | WebSocketInitializerReadvertiseTest | test | WebSocketInitializerReadvertiseTests |
| F9 | WebSocketInitializerSessionTest | test | WebSocketInitializerSessionTests |
| F9 | WebSocketLivenessMonitorTest | test | WebSocketLivenessMonitorTests |
| F9 | WebSocketManagerConnectionTest | test | WebSocketManagerConnectionTests |
| F9 | WebSocketManagerInboundPipelineTest | test | WebSocketManagerInboundPipelineTests |
| F9 | WebSocketManagerInboxJournalTest | test | MISSING |
| F9 | WebSocketManagerOnionRouteTest | test | WebSocketManagerOnionRouteTests |
| F9 | WebSocketManagerRatchetTest | test | WebSocketManagerInboundPipelineTests |
| F9 | WebSocketRepositoryImplTest | test | WebSocketRepositoryImplTests |
| F9 | WhistleAcceptReceiptOrderingTest | test | WhistleAcceptReceiptOrderingTests |
| F9 | WireLimitsTest | test | WireLimitsTests |
| F10 | AutoDeleteJobTest | test | AutoDeleteJobTests |
| F10 | AutoDownloadSettingsRepositoryImplTest | test | AutoDownloadSettingsRepositoryImplTests |
| F10 | BackupReminderTest | test | BackupReminderTests |
| F10 | ChangePinViewModelTest | test | ChangePinViewModelTests |
| F10 | GetAvailableLanguagesUseCaseTest | test | LanguageUseCaseTests |
| F10 | LanguageRepositoryImplTest | test | LanguageRepositoryImplTests |
| F10 | LicencesChunksTest | test | MISSING |
| F10 | LowSpaceTest | test | LowSpaceTests |
| F10 | MediaQualityOptionsTest | test | MISSING |
| F10 | PrivacyAndLockStringsTest | test | MISSING |
| F10 | SetLanguageUseCaseTest | test | LanguageUseCaseTests |
| F10 | SettingsLayoutTest | test | MISSING |
| F10 | SettingsModalHazeTest | test | SettingsModalHazeTests |
| F10 | SettingsPrivacyEntryTest | test | MISSING |
| F10 | SettingsViewModelTest | test | SettingsViewModelTests |
| F10 | StorageRepositoryImplTest | test | StorageRepositoryImplTests |
| F10 | TorSettingsScreenTest | test | TorSettingsScreenTests |
| F10 | TorSettingsViewModelTest | test | TorSettingsViewModelTests |
| F10 | UpdateChannelTest | test | MISSING |
| F10 | UpdateDisplayNameUseCaseTest | test | UpdateDisplayNameUseCaseTests |
| F10 | UpdateLevelTest | test | UpdateLevelTests |
| L10n | NotificationStringsTest | test | NotificationStringsTests |
| L10n | WhistleAttachmentStringsTest | test | WhistleAttachmentStringsTests, WhistleAttachmentWarningTextTests |
| Other | AccountUnlockTest | test | MISSING |
| Other | AndroidReminderAlarmTest | test | MISSING |
| Other | AndroidScheduledSendAlarmTest | test | not portable: they test the exact alarm and the receiver and worker it wakes; iOS has neither (see Platform differences, Scheduled send) |
| Other | ApplicationInjectionTest | test | ApplicationInjectionTests |
| Other | ApplyDefaultChatTimerUseCaseTest | test | MISSING |
| Other | ArchiveFormatTest | test | ArchiveFormatTests |
| Other | AttemptBudgetTest | test | MISSING |
| Other | BackgroundScopeHandlerTest | test | MISSING |
| Other | BackupArchiveTest | test | BackupArchiveTests |
| Other | BackupCryptoTest | test | BackupCryptoTests |
| Other | BackupRulesTest | test | BackupRulesTests |
| Other | BackupScaffoldUiTest | test | MISSING |
| Other | BackupWorkHoldTest | test | BackupWorkHoldTests |
| Other | BaseViewModelTest | test | BaseViewModelTests |
| Other | BuildLinkPreviewUseCaseTest | test | BuildLinkPreviewUseCaseTests |
| Other | CallControlLookTest | test | not portable: calls are out of scope on iOS |
| Other | CallDayTest | test | MISSING |
| Other | CallDeclineActionTest | test | not portable: calls are out of scope on iOS |
| Other | CallFrameHandlerTest | test | not portable: calls are out of scope on iOS |
| Other | CallFreshnessTest | test | not portable: calls are out of scope on iOS |
| Other | CallLinkHoldsTest | test | not portable: calls are out of scope on iOS |
| Other | CallLogRoomTest | test | not portable: calls are out of scope on iOS |
| Other | CallManagerIncomingTest | test | not portable: calls are out of scope on iOS |
| Other | CallManagerNegotiationTest | test | not portable: calls are out of scope on iOS |
| Other | CallManagerOutgoingTest | test | not portable: calls are out of scope on iOS |
| Other | CallManagerPushRingTest | test | not portable: calls are out of scope on iOS |
| Other | CallManagerReviewFixesTest | test | not portable: calls are out of scope on iOS |
| Other | CallMediaBuildTest | test | MISSING |
| Other | CallMediaEngineTest | test | not portable: calls are out of scope on iOS |
| Other | CallMediaLoopTest | test | not portable: calls are out of scope on iOS |
| Other | CallModelTest | test | not portable: calls are out of scope on iOS |
| Other | CallPeerResolverMuteTest | test | not portable: calls are out of scope on iOS |
| Other | CallQualityEstimatorTest | test | not portable: calls are out of scope on iOS |
| Other | CallRowLookTest | test | not portable: calls are out of scope on iOS |
| Other | CallSelectionTest | test | MISSING |
| Other | CallSignalCodecTest | test | CallSignalCodecTests |
| Other | CallSignalSenderTest | test | not portable: calls are out of scope on iOS |
| Other | CallSurfaceFollowTest | test | not portable: calls are out of scope on iOS |
| Other | CallsHeaderTest | test | MISSING |
| Other | CallsViewModelTest | test | MISSING |
| Other | ChatListSearchEntryTest | test | MISSING |
| Other | ChatRowCallPreviewTest | test | MISSING |
| Other | ChatWallpaperTest | test | ChatWallpaperTests |
| Other | ChoiceSheetSemanticsTest | test | MISSING |
| Other | ChooseInitialPrivacyLevelUseCaseTest | test | ChooseInitialPrivacyLevelUseCaseTests |
| Other | ClockFaultBannerTest | test | MISSING |
| Other | CloseOpenWhistlesUseCaseTest | test | CloseOpenWhistlesUseCaseTests |
| Other | ConnectFlowBackStackTest | test | MISSING |
| Other | ControlCodecsTest | test | MISSING |
| Other | ControlFrameHandlersTest | test | MISSING |
| Other | ControlFramesFixtureTest | test | ControlFramesFixtureTests |
| Other | ControlOutboxPictureTest | test | MISSING |
| Other | ControlOutboxProfileTest | test | ControlOutboxProfileTests |
| Other | ControlOutboxReactionEditTest | test | ControlOutboxReactionsAndEditsTests |
| Other | ControlOutboxRepositoryImplTest | test | ControlOutboxRepositoryImplTests |
| Other | CreateBackupViewModelTest | test | CreateBackupViewModelTests |
| Other | CropMathTest | test | MISSING |
| Other | DataLayerImportsTest | test | not portable: `UiLayerImportsTest`, `DomainLayerImportsTest` and `DataLayerImportsTest` scan the layers' imports; on iOS each layer is a package target whose dependencies keep it from the others, and NyxAppCore alone sees every module |
| Other | DefaultChatTimerRepositoryImplTest | test | MISSING |
| Other | DefaultNetworkChangesTest | test | not portable: calls are out of scope on iOS |
| Other | DefaultTorNetworkTest | test | MISSING |
| Other | DeleteFramesFixtureTest | test | DeleteFramesFixtureTests |
| Other | DeliveredReceiptBatcherTest | test | DeliveredReceiptBatcherTests |
| Other | DeviceWipeImplTest | test | DeviceWipeImplTests |
| Other | DidRebindReceiverTest | test | MISSING |
| Other | DidRebindSchedulerTest | test | MISSING |
| Other | DidRebindSenderTest | test | MISSING |
| Other | DisplayNameSanitizerTest | test | DisplayNameSanitizerTests |
| Other | DomainLayerImportsTest | test | not portable: `UiLayerImportsTest`, `DomainLayerImportsTest` and `DataLayerImportsTest` scan the layers' imports; on iOS each layer is a package target whose dependencies keep it from the others, and NyxAppCore alone sees every module |
| Other | DoubleTapStoreTest | test | MISSING |
| Other | DuressPinViewModelTest | test | DuressPinViewModelTests |
| Other | DuressSilenceTest | test | DuressSilenceTests |
| Other | DuressStringsTest | test | MISSING |
| Other | ErasedNoticeStoreImplTest | test | ErasedNoticeStoreImplTests |
| Other | ErrorHandlerTest | test | ErrorHandlerTests |
| Other | ErrorHandlingStringsTest | test | MISSING |
| Other | ExportScopeTest | test | ExportScopeTests |
| Other | FamilySlotsTest | test | MISSING |
| Other | FlexibleUpdateBannerTest | test | MISSING |
| Other | FlexibleUpdatePreferencesTest | test | MISSING |
| Other | FlexibleUpdateRepositoryImplTest | test | MISSING |
| Other | FlexibleUpdateViewModelTest | test | MISSING |
| Other | ForwardAttachmentRepositoryImplTest | test | ForwardAttachmentRepositoryImplTests |
| Other | GlassPrimitivesOnlyTest | test | GlassPrimitivesOnlyTests |
| Other | GuardedDnsTest | test | GuardedDnsTests, OnionNameRefusalTests |
| Other | HalfTrickleGateTest | test | not portable: calls are out of scope on iOS |
| Other | HeadTagScannerTest | test | HeadTagScannerTests |
| Other | HiddenChatsViewModelTest | test | HiddenChatsViewModelTests |
| Other | HiddenCodeViewModelTest | test | HiddenCodeViewModelTests |
| Other | HiddenConversationsRepositoryTest | test | MISSING |
| Other | HiddenRevealTest | test | MISSING |
| Other | IceBatcherTest | test | not portable: calls are out of scope on iOS |
| Other | IceServersClientTest | test | not portable: calls are out of scope on iOS |
| Other | InAppNotifierTest | test | InAppNotifierTests |
| Other | InAppUpdateRepositoryImplTest | test | MISSING |
| Other | InboundReceivedAtTest | test | InboundReceivedAtTests |
| Other | InboundReplayIdempotenceTest | test | MISSING |
| Other | IncomingChatDeleteHandlerTest | test | IncomingChatDeleteHandlerTests |
| Other | IsolatedProcessStartTest | test | not portable: iOS has no isolated decoder process and no Media3 |
| Other | KeyFreeEntryPointsImportsTest | test | KeyFreeEntryPointsImportsTests |
| Other | KeyboardAndLinkPreviewSettingsTest | test | MISSING |
| Other | LandscapeLayoutUiTest | test | MISSING |
| Other | LinkPreviewCodecTest | test | LinkPreviewCodecTests |
| Other | LinkPreviewFetcherTest | test | LinkPreviewFetcherTests |
| Other | LinkUrlPolicyTest | test | LinkUrlPolicyTests |
| Other | LoggerBlobRedactionTest | test | LoggerBlobRedactionTests |
| Other | LoggerNeutralTextTest | test | MISSING |
| Other | LoggerSanitizeTest | test | LoggerSanitizeTests |
| Other | LowSpaceBannerViewModelTest | test | LowSpaceBannerViewModelTests |
| Other | MailboxCallHoldsTest | test | not portable: calls are out of scope on iOS |
| Other | MailboxSchedulerTest | test | MailboxSchedulerTests |
| Other | MainOnionRouteTest | test | MainOnionRouteTests |
| Other | MainRouteIsolationTest | test | MainRouteWiringTests |
| Other | MediaEditorViewModelTest | test | MISSING |
| Other | MediaPlanTest | test | not portable: calls are out of scope on iOS |
| Other | MediaQualityRepositoryImplTest | test | MediaQualityRepositoryImplTests |
| Other | MediatorEndpointRepositoryImplTest | test | MediatorEndpointRepositoryImplTests |
| Other | MediatorFundTransportTest | test | MISSING |
| Other | MediatorInviteKeysTest | test | MediatorInviteKeysTests, PrekeyExchangeTests |
| Other | MediatorInviteSlotsTest | test | MediatorInviteSlotsTests |
| Other | MediatorRouteControllerTest | test | MediatorRouteControllerTests |
| Other | MediatorRouteStoreTest | test | MediatorRouteStoreTests |
| Other | MentionsFixtureTest | test | MentionsFixtureTests |
| Other | MentionsFlowTest | test | MISSING |
| Other | MergedManifestTest | test | not portable: Firebase, backup rules, the isolated decoder, Android's services and providers and WorkManager's start-up have no counterpart; the background tasks and their mode are `AppBundleTests`, the entitlements `EntitlementsTests` |
| Other | MuteDurationTest | test | MISSING |
| Other | NameRevBackupTest | test | MISSING |
| Other | NewConversationChoicesTest | test | NewConversationChoicesTests |
| Other | NewStringsTest | test | MISSING |
| Other | NoRippleTest | test | MISSING |
| Other | NoticeControllerTest | test | InAppNotifierTests |
| Other | NyxIconsTest | test | MISSING |
| Other | ObserveMainTorNoticeUseCaseTest | test | ObserveMainTorNoticeUseCaseTests |
| Other | ObserveStandardOfferUseCaseTest | test | ObserveStandardOfferUseCaseTests |
| Other | OldInstallProbeImplTest | test | not portable: iOS has no probe of an old install's Keystore aliases, as nothing is installed from before the vault; `InstallReset` runs before the container (see Keys, Uninstall). |
| Other | OneNoticeSurfaceTest | test | OneNoticeSurfaceTests |
| Other | OnionHostsTest | test | OnionHostsTests, Sha3256Tests |
| Other | OnionNetworkSecurityConfigTest | test | MISSING |
| Other | OutboundSdpCheckTest | test | not portable: calls are out of scope on iOS |
| Other | PairingCryptoTest | test | PairingCryptoTests |
| Other | PayBillingSourceTest | test | MISSING |
| Other | PayEngineCredentialsTest | test | MISSING |
| Other | PayEngineFundTest | test | MISSING |
| Other | PayEngineIssueTest | test | MISSING |
| Other | PayEngineMailboxRenewalTest | test | MISSING |
| Other | PayEngineWalletTest | test | MISSING |
| Other | PayHttpTest | test | MISSING |
| Other | PayKeysTest | test | MISSING |
| Other | PeerBundleTest | test | MISSING |
| Other | PeerDidTest | test | PeerDIDTests |
| Other | PendingConnectionStringsTest | test | MISSING |
| Other | PendingGroupFramesTest | test | PendingGroupFramesTests |
| Other | PendingNoteRequestStoreTest | test | MISSING |
| Other | PhraseClipboardTest | test | not portable: it tests the clip `PhraseClipboard` marks sensitive and clears after a minute unless something else was copied since; iOS writes the phrase with `SensitivePasteboard`, which sets the expiry and `localOnly` and leaves the clearing to the system (`SensitivePasteboardTests`). |
| Other | PhraseGridUiTest | test | not portable: it measures every text of the grid in Compose at six widths and font scales; `PhraseGrid` takes the first of three, two or one columns that fits (`ViewThatFits`, which measures the words), and the simulator's layout is not read by a unit test. |
| Other | PinCodecTest | test | MISSING |
| Other | PinScreensLayoutUiTest | test | MISSING |
| Other | PinStringsTest | test | MISSING |
| Other | PlayHoldingTest | test | MISSING |
| Other | PlaybackSpeedRepositoryImplTest | test | PlaybackSpeedRepositoryImplTests |
| Other | PrePinInjectionGraphTest | test | NSEKeyFreeTests |
| Other | PrekeyCodecTest | test | MISSING |
| Other | PresenceCheckViewModelTest | test | PresenceCheckViewModelTests |
| Other | PrivacyLevelBackupTest | test | MISSING |
| Other | PrivacyLevelSetupViewModelTest | test | PrivacyLevelSetupViewModelTests |
| Other | PrivacyLevelTest | test | MISSING |
| Other | ProfileFramesFixtureTest | test | ProfileFramesFixtureTests |
| Other | ProfileHandlersTest | test | MISSING |
| Other | PurchaseUpdatesTest | test | MISSING |
| Other | RatchetAdversarialTest | test | MISSING |
| Other | RatchetBackupTest | test | MISSING |
| Other | RatchetDesyncTest | test | MISSING |
| Other | RatchetDidRebindCrossingTest | test | MISSING |
| Other | RatchetSealerTest | test | RatchetSealerTests |
| Other | RatchetServiceTest | test | RatchetServiceTests |
| Other | RatchetVectorDeviceTest | androidTest | MISSING |
| Other | RatchetWhistleRebindTest | test | MISSING |
| Other | ReactionEditFramesSendTest | test | MessageEditBodyTests |
| Other | RecoverInterruptedRestoreUseCaseTest | test | RecoverInterruptedRestoreUseCaseTests |
| Other | RecoveryPhraseTest | test | RecoveryPhraseTests |
| Other | RedeemCodeTest | test | MISSING |
| Other | RelayCandidatesTest | test | not portable: calls are out of scope on iOS |
| Other | RelayPeerConfigTest | test | not portable: calls are out of scope on iOS |
| Other | RelayStatsGuardTest | test | not portable: calls are out of scope on iOS |
| Other | ReminderIndexStoreTest | test | MISSING |
| Other | ReminderReceiverTest | test | MISSING |
| Other | ReminderRulesTest | test | ReminderRulesTests |
| Other | RemindersTest | test | MISSING |
| Other | RemoteFrameWatchTest | test | not portable: calls are out of scope on iOS |
| Other | ReplyToCodecTest | test | ReplyToBudgetTests, ReplyToCodecTests |
| Other | RestoreFileViewModelTest | test | RestoreFileViewModelTests |
| Other | RestoreTransferViewModelTest | test | RestoreTransferViewModelTests |
| Other | RetireDeviceUseCaseTest | test | RetireDeviceUseCaseTests |
| Other | RingPresentationTest | test | not portable: calls are out of scope on iOS |
| Other | RoomDatabaseCompactionTest | test | MISSING |
| Other | RoutedLinkPreviewSourceTest | test | RoutedLinkPreviewSourceTests |
| Other | RtcConfigurationMapperTest | test | not portable: calls are out of scope on iOS |
| Other | ScheduledSendWakeTest | test | not portable: they test the exact alarm and the receiver and worker it wakes; iOS has neither (see Platform differences, Scheduled send) |
| Other | ScreenSecurityStoreTest | test | ScreenSecurityStoreTests |
| Other | SdpRelayFilterTest | test | SdpRelayFilterTests |
| Other | SecurityAuditRatchetsTest | test | MISSING |
| Other | SendTransferViewModelTest | test | SendTransferViewModelTests |
| Other | SetChatTimerUseCaseTest | test | ControlOutboxUseCasesTests |
| Other | SetPrivacyLevelUseCaseTest | test | SetPrivacyLevelUseCaseTests |
| Other | SocketHoldImplTest | test | MISSING |
| Other | SplitStateStaysPrivateTest | test | MISSING |
| Other | StandardReturnTest | test | StandardReturnTests |
| Other | StatsMapperTest | test | not portable: calls are out of scope on iOS |
| Other | StorageTextTest | test | MISSING |
| Other | StorageViewModelTest | test | StorageViewModelTests |
| Other | StorageWorkViewModelTest | test | StorageWorkViewModelTests |
| Other | StoreProbeConstantsTest | test | StoreProbeConstantsTests |
| Other | SubscriptionBannerViewModelTest | test | SubscriptionBannerViewModelTests |
| Other | SubscriptionGateTest | test | MISSING |
| Other | SubscriptionStatusTest | test | SubscriptionStatusTests |
| Other | SupersededViewModelTest | test | SupersededViewModelTests |
| Other | TablerIconsOnlyTest | test | MISSING |
| Other | ThirdPartyNoticesTest | test | ThirdPartyNoticesTests |
| Other | TorBridgeStoreTest | test | TorBridgeStoreTests |
| Other | TorBridgesTest | test | TorBridgesTests |
| Other | TorControllerTest | test | TorControllerTests |
| Other | TorHttpTest | test | OnionDialPolicyTests, TorHttpTests |
| Other | TorModuleTest | test | OnionHostsTests |
| Other | TorPayRouteTest | test | MISSING |
| Other | TorRepositoryImplTest | test | TorRepositoryImplTests |
| Other | TorRoutePolicyTest | test | TorRoutePolicyTests |
| Other | TorRouteWatchTest | test | TorRouteWatchTests |
| Other | TorSocksCredentialsTest | test | MISSING |
| Other | TorSocksLoggingTest | test | MISSING |
| Other | TorUseCasesTest | test | TorUseCasesTests |
| Other | TransferLoopbackTest | test | TransferLoopbackTests |
| Other | TransferQrPayloadTest | test | TransferQrPayloadTests |
| Other | TurnUrlFilterTest | test | not portable: calls are out of scope on iOS |
| Other | UiLayerImportsTest | test | not portable: `UiLayerImportsTest`, `DomainLayerImportsTest` and `DataLayerImportsTest` scan the layers' imports; on iOS each layer is a package target whose dependencies keep it from the others, and NyxAppCore alone sees every module |
| Other | UnifiedPushConnectorBoundaryTest | test | MISSING |
| Other | UpdateLinkTest | test | MISSING |
| Other | UpdateRequiredViewModelTest | test | UpdateRequiredViewModelTests |
| Other | UpdateStringsTest | test | MISSING |
| Other | UpdateWiringTest | test | MISSING |
| Other | VerificationSurfacesTest | test | VerificationSurfacesTests |
| Other | VerifyLinkCodecTest | test | MISSING |
| Other | Vp8OnlyCodecFactoriesTest | test | not portable: calls are out of scope on iOS |
| Other | WakeBootReceiverTest | test | MISSING |
| Other | WakeHitsTest | test | WakeHitsTests |
| Other | WakeLogPageTest | test | WakeLogPageTests |
| Other | WakeLogPassTest | test | WakeLogPassTests |
| Other | WakeTagStoreTest | test | WakeTagStoreTests |
| Other | WakeTagsTest | test | WakeTagsTests |
| Other | WarningConsentTest | test | not portable: calls are out of scope on iOS |
| Other | WebRtcRuntimeLazinessTest | test | not portable: calls are out of scope on iOS |
| Other | WebSocketRepositoryImplMailboxTest | test | MISSING |
| Other | WhistleEraseTest | test | MISSING |
| Other | WhistleIsolationTest | test | WhistleIsolationTests |
| Other | WipeMarkerImplTest | test | not portable: iOS has no wipe marker, as the reset runs before anything is built and needs no restart; its one file is `InstallReset`'s install marker (see Keys, Uninstall). |
| Other | WritePinAttemptInfoTest | test | MISSING |

<!-- parity-audit:end -->
