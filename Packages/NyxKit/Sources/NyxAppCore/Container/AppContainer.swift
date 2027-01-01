import FeatureLock
import Foundation
import NyxAttachments
import NyxData
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxPush
import NyxPushCore
import NyxSecurity
import NyxShareCore
import NyxTor
import NyxWhistle
import UIKit

/// The app's object graph before any PIN: what nyx-android's Hilt `SingletonComponent` provides,
/// one instance of each, built the first time it is asked for (`Singles`), as Hilt builds a
/// singleton behind a `dagger.Lazy` on its first `get()`.
///
/// Building the container, and every member of it, derives no key, opens no Navia and opens no
/// database (`docs/protocols/push.md`, `KeyFreeProcessStartTests`): what reaches the encrypted
/// database is the `SessionContainer`, whose database handle opens at the PIN
/// (`AuthenticationStateManager`, through `SessionDatabaseLock`) and closes at the lock, so a
/// query before the PIN or after the lock fails with `NyxDatabaseError.closed`. The members that
/// reach the session take it through closures, as Android's take `dagger.Lazy`, and resolve it
/// only when they run inside a session.
///
/// The process makes one container, in the app delegate, on the main actor; every member is safe
/// from any thread. A build that has no mediator (`AppPlatform.endpoint` nil) builds the socket
/// over `UnconfiguredMediatorConnecting`, so nothing dials, and the directory has no origin.
public final class AppContainer: Sendable {
  public let platform: AppPlatform
  let singles = Singles()
  let remoteNotificationRegistration: any RemoteNotificationRegistration
  /// The players of the app: the player factory's, and the app lock's to release. Made with the
  /// container, on the main actor, where they live.
  let attachmentPlayers: AttachmentPlayers
  /// What the login's PIN pad and the call's share, for the life of the process.
  @MainActor let loginPads: LoginPads

  @MainActor
  public init(platform: AppPlatform) {
    self.platform = platform
    self.remoteNotificationRegistration = platform.remoteNotificationRegistration()
    self.attachmentPlayers = AttachmentPlayers()
    self.loginPads = LoginPads()
  }

  /// The instance under the calling member's name.
  func single<Value: Sendable>(_ key: String = #function, _ make: () throws -> Value) rethrows
    -> Value
  {
    // What is built once may start work that lasts: none of it takes on the reach of whatever
    // happened to ask for it first (`MailboxReach`)
    try MailboxReach.$current.withValue(nil) { try singles.value(key, make) }
  }

  // MARK: - The session

  /// The database-backed graph, built at its first request, the same one every time after. Its
  /// database handle is not open until the PIN opens the session
  /// (`SessionDatabaseLock.openForSession()`), and is closed again at the lock; the stores built
  /// over it survive both.
  public func session() -> SessionContainer {
    single("session") { SessionContainer(app: self) }
  }

  /// Whether the session's graph has been built in this process.
  var isSessionOpened: Bool { singles.isBuilt("session") }

  // MARK: - Keys and security

  public var keyGate: KeyGate { single { KeyGate() } }
  public var securePreferences: SecurePreferences {
    single { SecurePreferences(accessGroup: platform.keychainAccessGroup) }
  }
  var securityPreferences: SecurityPreferences {
    single { SecurityPreferences(accessGroup: platform.keychainAccessGroup) }
  }
  /// Argon2id through Navia, the PIN stretch of the vault's KEK.
  var argon2Kdf: NaviaArgon2Kdf { single { NaviaArgon2Kdf() } }
  /// The key vault, which is also the `PinProtector`: one instance, since it serialises the
  /// vault file.
  public var keyVault: KeyVault {
    single {
      KeyVault(
        argon2: argon2Kdf, keyGate: keyGate, accessGroup: platform.keychainAccessGroup,
        // A new vault is a new account: the check of the one before it must not reach it
        onCreated: { [unowned self] in presenceCheck.reset() })
    }
  }
  /// The one-time ticket a parked session resumes from, in the app's private Keychain group.
  var sessionTicket: KeychainSessionTicket {
    single {
      KeychainSessionTicket(accessGroup: platform.keychainAccessGroup, presence: presenceCheck)
    }
  }
  public var biometricVault: BiometricVaultImpl {
    single {
      BiometricVaultImpl(
        keyVault: keyVault, keyGate: keyGate, accessGroup: platform.keychainAccessGroup,
        presence: presenceCheck)
    }
  }
  /// The presence check's deadline, in a file that a launch on a locked phone can read.
  var presenceStateStore: FilePresenceStateStore {
    single { FilePresenceStateStore(directory: platform.applicationSupportDirectory) }
  }
  /// The presence check. It builds no vault, erase or session until a deadline has passed.
  public var presenceCheck: PresenceCheck {
    single {
      PresenceCheck(
        store: presenceStateStore, clock: SystemPresenceClock(),
        scheduler: SystemPresenceScheduler(),
        vault: { [unowned self] in keyVault }, duress: { [unowned self] in duressWipe },
        sessionLock: { [unowned self] in
          PresenceSessionLock(
            session: authenticationStateManager,
            navigateToLogin: { [unowned self] in
              navigationHandler.navigateAndClearStack(Destinations.login)
            })
        },
        holdBackground: { PresenceBackgroundHold.begin() })
    }
  }
  /// The launch handler of the presence check's background task.
  public var presenceWorker: PresenceWorker {
    single { PresenceWorker(check: presenceCheck) }
  }
  /// The session's database as the session manager locks and opens it.
  var sessionDatabaseLock: SessionDatabaseLock {
    single {
      SessionDatabaseLock(
        open: { [unowned self] mustExist in
          try await session().database.openForSession(
            mustExist: mustExist, onDamaged: { [chatsDamagedNotice] in chatsDamagedNotice.raise() })
        },
        isOpened: { [unowned self] in isSessionOpened },
        close: { [unowned self] in await session().database.closeForLock() })
    }
  }
  var jailbreakDetector: JailbreakDetector { single { JailbreakDetector() } }
  var appIntegrityChecker: AppIntegrityChecker {
    single { AppIntegrityChecker() }
  }
  var securityRepository: SecurityRepositoryImpl {
    single {
      SecurityRepositoryImpl(
        preferences: securePreferences,
        pinAttemptManager: PinAttemptManager(preferences: securePreferences),
        jailbreakDetector: jailbreakDetector, appIntegrityChecker: appIntegrityChecker,
        keyVault: keyVault,
        // Lazy: the login is built before any PIN, and the response reaches the session and the
        // wipe, which need none of it until a duress PIN is typed
        duressResponse: { [unowned self] in duressWipe }, presence: presenceCheck)
    }
  }
  /// The device's integrity checks, which the app delegate runs at launch and the security
  /// warning follows.
  public var securityManager: SecurityManager {
    single {
      SecurityManager(
        jailbreakDetector: jailbreakDetector, appIntegrityChecker: appIntegrityChecker,
        securityPreferences: securityPreferences)
    }
  }
  var deviceIntegrityRepository: DeviceIntegrityRepositoryImpl {
    single {
      DeviceIntegrityRepositoryImpl(
        securityManager: securityManager, securityPreferences: securityPreferences)
    }
  }
  var biometricsRepository: BiometricsRepositoryImpl { single { BiometricsRepositoryImpl() } }

  // MARK: - User, onboarding and settings

  var userRepository: UserRepositoryImpl {
    single {
      UserRepositoryImpl(
        userPreferences: securePreferences,
        accountStore: { [unowned self] in session().accountStore },
        openDatabase: openSessionDatabase, pinProtector: keyVault)
    }
  }
  var onboardingRepository: OnboardingRepositoryImpl { single { OnboardingRepositoryImpl() } }
  var languageRepository: LanguageRepositoryImpl {
    single {
      LanguageRepositoryImpl(userPreferences: securePreferences, localeManager: localeManager)
    }
  }
  public var localeManager: LocaleManager { single { LocaleManager() } }
  var qrScanRepository: QrScanRepositoryImpl { single { QrScanRepositoryImpl() } }
  var qrCodeRenderer: QrCodeGenerator { single { QrCodeGenerator() } }
  /// An invite link that waits for its "Add <name>?" confirmation. It holds the link in memory
  /// only, so it is the app's one store, never written down.
  public var pendingInviteStore: PendingInviteStore { single { PendingInviteStore() } }
  /// The word-code requests that wait for a subscription, in memory only.
  var unpaidCodeStore: UnpaidCodeStore { single { UnpaidCodeStore() } }
  /// A verification link that waits for its "Verify <name>?" sheet, in memory only like the invite
  /// link beside it.
  public var pendingVerifyLinkStore: PendingVerifyLinkStore {
    single { PendingVerifyLinkStore() }
  }
  /// What another app shared into Nyx, which waits in memory for the user to pick a conversation
  /// (`PendingShareStore`). A share that leaves without being placed takes the copies the app made
  /// for it along.
  public var pendingShareStore: PendingShareStore {
    single {
      let picks = pickedFiles
      return PendingShareStore(onDropped: { content in
        for uri in content.media + content.documents { picks.discard(uri) }
      })
    }
  }
  /// The share extension's hand-over directory in the app group, or nil without one.
  var shareInbox: ShareInbox? { platform.shareInbox }
  /// Takes what the share extension staged into the app, once the user is signed in.
  @MainActor var stagedShareIntake: StagedShareIntake {
    single {
      let authentication = authenticationStateManager
      return StagedShareIntake(
        inbox: shareInbox, files: pickedFiles, pending: pendingShareStore,
        // The lock flag is set at once, the authenticated flag only when its teardown ends
        isSignedIn: { authentication.isFullyAuthenticated() && !authentication.isLocked },
        startCleanup: startCleanup, qrErrorProvider: qrErrorProvider)
    }
  }
  /// The start's cleanup of leftovers, which a claim of a staged share waits for.
  var startCleanup: StartCleanup { single { StartCleanup() } }
  var autoDownloadPreferences: UserAutoDownloadPreferences {
    single { UserAutoDownloadPreferences(preferences: securePreferences) }
  }
  /// The palette the user chose, in the same preferences. Read once, here, so the first frame is
  /// drawn in the right palette.
  public var themeModeStore: ThemeModeStore {
    single { ThemeModeStore(preferences: autoDownloadPreferences) }
  }
  /// The "Screen security" switch, in the same preferences. Read once, here, so the first frame is
  /// drawn under the right protection.
  public var screenSecurityStore: ScreenSecurityStore {
    single { ScreenSecurityStore(preferences: autoDownloadPreferences) }
  }
  /// What a double tap on a bubble does, in the same preferences.
  public var doubleTapStore: DoubleTapStore {
    single { DoubleTapStore(preferences: autoDownloadPreferences) }
  }
  /// The lifetime new chats start with, in the same preferences.
  public var newChatTimerStore: NewChatTimerStore {
    single { NewChatTimerStore(preferences: autoDownloadPreferences) }
  }
  /// How large message text is drawn, in the same preferences.
  public var messageTextSizeStore: MessageTextSizeStore {
    single { MessageTextSizeStore(preferences: autoDownloadPreferences) }
  }
  /// The link preview switch, in the same preferences as the attachment settings.
  var linkPreviewSettingRepository: LinkPreviewSettingRepositoryImpl {
    single { LinkPreviewSettingRepositoryImpl(preferences: autoDownloadPreferences) }
  }
  /// The incognito keyboard switch of ordinary chats, in the same preferences.
  var incognitoKeyboardSettingRepository: IncognitoKeyboardSettingRepositoryImpl {
    single { IncognitoKeyboardSettingRepositoryImpl(preferences: autoDownloadPreferences) }
  }
  /// The media quality of the photos and videos that are sent, in the same preferences.
  var mediaQualityRepository: MediaQualityRepositoryImpl {
    single { MediaQualityRepositoryImpl(preferences: autoDownloadPreferences) }
  }
  /// How often each emoji was used as a reaction, in the same preferences.
  var reactionUsageStore: ReactionUsageStoreImpl {
    single { ReactionUsageStoreImpl(preferences: autoDownloadPreferences) }
  }
  /// The one policy the app answers the system's question about keyboards of other apps with, and
  /// the composers that block them take their blocks from.
  public var thirdPartyKeyboardPolicy: ThirdPartyKeyboardPolicy {
    single { ThirdPartyKeyboardPolicy() }
  }
  /// The decoded pictures of avatars and organisation logos, in memory only: the loader's, and the
  /// app lock's to empty.
  var orgLogoCache: OrgLogoCache { single { OrgLogoCache() } }
  /// What loads the pictures of avatars and organisation logos: the mediator's origin alone, over
  /// Tor, behind the hardened decoder (`OrgLogoFetcher`).
  public var remoteImageLoader: any RemoteImageLoading {
    single {
      OrgLogoImageLoader(
        fetcher: OrgLogoFetcher(
          transport: directoryTransport, originConfig: mediatorOrigin,
          decoder: HardenedImageDecoder(), cache: orgLogoCache))
    }
  }
  /// Whether the phone has a passcode, which onboarding, the restore screens and Settings warn
  /// about.
  var deviceLockState: PasscodeDeviceLockState { single { PasscodeDeviceLockState() } }
  /// What builds the preview of a link the user typed: the guarded fetch, thumbnails over the
  /// hardened decoder.
  var linkPreviewSource: RoutedLinkPreviewSource {
    single { RoutedLinkPreviewSource(fetcher: linkPreviewFetcher, route: mediatorRouteStore) }
  }
  var linkPreviewFetcher: LinkPreviewFetcher {
    single {
      LinkPreviewFetcher.production(
        thumbnailer: LinkPreviewThumbnailer(decoder: HardenedImageDecoder()), gate: clearnetGate)
    }
  }
  var autoDownloadSettingsRepository: AutoDownloadSettingsRepositoryImpl {
    single { AutoDownloadSettingsRepositoryImpl(preferences: autoDownloadPreferences) }
  }
  /// The speed voice notes play at, in the same preferences.
  var playbackSpeedRepository: PlaybackSpeedRepositoryImpl {
    single { PlaybackSpeedRepositoryImpl(preferences: autoDownloadPreferences) }
  }
  /// Whether the whistle voice-note warning has been shown, in the same preferences.
  var whistleVoiceWarningRepository: WhistleVoiceWarningRepositoryImpl {
    single { WhistleVoiceWarningRepositoryImpl(preferences: autoDownloadPreferences) }
  }
  /// Whether the profile picture notice has been shown, in the same preferences.
  var pictureNoticeRepository: PictureNoticeRepositoryImpl {
    single { PictureNoticeRepositoryImpl(preferences: autoDownloadPreferences) }
  }
  /// The network status of the banner. It starts its path monitor as it is built, as Android's
  /// starts its network callback, so it is built by the first screen that shows the banner.
  var networkConnectivityRepository: NetworkConnectivityRepositoryImpl {
    single {
      NetworkConnectivityRepositoryImpl(
        session: pinnedSession, originConfig: mediatorOrigin, gate: clearnetGate)
    }
  }

  /// The pinned session of the plain HTTPS calls to the mediator: the connectivity probe and the
  /// organisation logos. It refuses every redirect, and its trust check pins the mediator.
  var pinnedSession: PinnedSession { single { PinnedSession(gate: clearnetGate) } }

  // MARK: - The route of the main account

  /// The choice of "Use Tor for all chats", which every clearnet session of the app asks.
  public var mediatorRouteStore: MediatorRouteStore {
    single {
      MediatorRouteStore(
        preferences: autoDownloadPreferences,
        pushMirror: FilePushAllowedMirror(directory: platform.applicationSupportDirectory))
    }
  }
  var clearnetGate: ClearnetGate { single { ClearnetGate(route: mediatorRouteStore) } }

  /// What the main account holds of Tor while its route is Tor.
  var mainOnionRoute: MainOnionRoute {
    single {
      MainOnionRoute(
        tor: torController, bridges: torBridges, torHttp: torHttp, onionHosts: platform.onionHosts,
        clock: ContinuousClock(), log: NyxLog(.whistles))
    }
  }

  /// Moves the main account between the clearnet and Tor.
  var mediatorRouteController: MediatorRouteController {
    single {
      MediatorRouteController(
        store: mediatorRouteStore, onion: mainOnionRoute, onionHosts: platform.onionHosts,
        moveSocket: { [unowned self] in webSocketManager.onRouteChanged() },
        stopClearnet: { [unowned self] in
          linkPreviewFetcher.cancelInFlight()
          Task { [pinnedSession, blobHttpClient] in
            async let probe: Void = pinnedSession.cancelInFlight()
            async let blobs: Void = blobHttpClient.cancelInFlight()
            _ = await (probe, blobs)
          }
        },
        log: NyxLog(.whistles))
    }
  }
  public var mediatorRouteRepository: MediatorRouteRepositoryImpl {
    single {
      MediatorRouteRepositoryImpl(store: mediatorRouteStore, controller: mediatorRouteController)
    }
  }

  /// Why the chats are not connected while all chats go through Tor, for the chat screens.
  public var observeMainTorNotice: ObserveMainTorNoticeUseCase {
    single {
      let tor = torRepository
      let authentication = authenticationStateManager
      return ObserveMainTorNoticeUseCase(
        routes: mediatorRouteRepository, connection: webSocketRepository,
        torRoute: { tor.route() },
        observeSessionOpen: { authentication.observeIsAuthenticated() },
        visibility: platform.visibility, network: networkConnectivityRepository,
        // It does not run while the phone sleeps
        clock: SuspendingClock())
    }
  }

  /// The offer of Standard after a long wait for Tor, one state for the whole app.
  public var observeStandardOffer: ObserveStandardOfferUseCase {
    // As the strip's, the clock does not run while the phone sleeps
    single { makeStandardOffer(connection: webSocketRepository, clock: SuspendingClock()) }
  }

  /// `observeStandardOffer` over a socket and a clock, which a test gives it.
  func makeStandardOffer(
    connection: any WebSocketRepository, clock: any Clock<Duration>
  ) -> ObserveStandardOfferUseCase {
    let authentication = authenticationStateManager
    return ObserveStandardOfferUseCase(
      routes: mediatorRouteRepository, connection: connection, tor: torRepository,
      observeSession: { authentication.observeSession() },
      visibility: platform.visibility, network: networkConnectivityRepository,
      // Asked only as an offer is made, so past the PIN
      isMainDevice: { [unowned self] in
        (try? await session().deviceDirectory.isMain()) ?? false
      },
      clock: clock)
  }

  /// Whether the chat list shows the way back from Standard.
  public var observeStandardReturn: ObserveStandardReturnUseCase {
    single {
      let authentication = authenticationStateManager
      return ObserveStandardReturnUseCase(
        routes: mediatorRouteRepository, tor: torRepository,
        observeSessionOpen: { authentication.observeIsUnlocked() },
        visibility: platform.visibility)
    }
  }

  public var switchToStandard: SwitchToStandardUseCase {
    SwitchToStandardUseCase(
      setPrivacyLevel: setPrivacyLevel, session: appLockObserver,
      observeStandardReturn: observeStandardReturn)
  }

  public var returnFromStandard: ReturnFromStandardUseCase {
    ReturnFromStandardUseCase(
      routes: mediatorRouteRepository, setPrivacyLevel: setPrivacyLevel, session: appLockObserver)
  }

  // MARK: - App-wide services

  /// The `delivered` receipts the handlers owe, sent in batches behind the next frame to their
  /// sender (a whistle's after a short hold); the app lock empties it. Its frames go out through
  /// the session's message repository.
  var deliveredReceipts: DeliveredReceiptBatcher {
    single {
      DeliveredReceiptBatcher(
        messages: { [unowned self] in session().messageRepository },
        visibility: platform.visibility,
        ridesAlong: { [unowned self] conversationId in
          let row = try? await session().conversationStore.getConversationById(conversationId)
          return row?.type != ConversationType.whistle.rawValue
        })
    }
  }

  public var errorHandler: ErrorHandlerImpl { single { ErrorHandlerImpl() } }
  public var qrErrorProvider: QrErrorProviderImpl { single { QrErrorProviderImpl() } }
  public var navigationHandler: NavigationHandlerImpl { single { NavigationHandlerImpl() } }
  /// The modal host's stand-in for the incoming invitation handler (`InvitationPrompterRelay`).
  var invitationPrompter: InvitationPrompterRelay { single { InvitationPrompterRelay() } }
  /// What says, once per process, that the open session met a damaged page.
  var chatsDamagedNotice: ChatsDamagedNotice { single { ChatsDamagedNotice() } }

  // MARK: - Session state and the app lock

  public var authenticationStateManager: AuthenticationStateManager {
    single {
      AuthenticationStateManager(
        naviaInitializer: NaviaInitializer(naviaRepository: naviaRepository),
        disconnectWebSocketUseCase: { [unowned self] in
          DisconnectWebSocketUseCase(
            webSocketRepository: webSocketRepository, receipts: deliveredReceipts)
        },
        removePushRegistration: { [unowned self] in
          RemovePushRegistrationUseCase(repository: pushRegistrar)
        },
        requestNotificationPermission: requestNotificationPermission,
        clearIncomingNotifications: ClearIncomingNotificationsUseCase(clearer: incomingNotifier),
        appLockCleanups: { [unowned self] in appLockCleanups },
        attachmentTransfers: { [unowned self] in sessionAttachmentTransfers },
        keyGate: keyGate, databaseLock: sessionDatabaseLock, ticket: sessionTicket,
        stopDeviceWork: { [unowned self] in await stopDeviceWork() },
        ensureLevelChosen: { [unowned self] in chooseInitialPrivacyLevel.ensureChosen() })
    }
  }

  /// The attachment transfers the session manager stops at a logout, which then empties the copies
  /// of the attach sheet's picks too.
  var sessionAttachmentTransfers: LogoutEmptyingTransfers {
    LogoutEmptyingTransfers(
      transfers: transferManager, picks: pickedFiles, pendingShare: pendingShareStore,
      shareInbox: shareInbox)
  }

  /// Android's `Set<AppLockCleanup>`: the transfers' cleanup, the camera's frames and videos, the
  /// copies of the attach sheet's picks, the share that waits for a conversation, the open hidden
  /// list, the count of wrong secret codes, what a linked device waits to hear of its chats, the
  /// `announce` asks under way, the lists already released, the ratchet's open accounts, and the
  /// `delivered` receipts still owed.
  var appLockCleanups: [any AppLockCleanup] {
    [
      transferLockCleanup, capturedFrames, cameraVideos, pickedFiles,
      PendingShareLockCleanup(store: pendingShareStore), hiddenReveal,
      session().hiddenCodeRepository, session().introductions, session().rootRequests,
      session().staleListRelay,
      RatchetLockCleanup(provider: ratchetCryptoProvider),
      deliveredReceipts,
    ]
  }

  /// Resumes the parked session and puts its screens back (`docs/parity.md`, IA2).
  @MainActor func resumeParkedSession() async {
    // A ticket that cannot be read leaves the login screen asking for the PIN
    guard (try? await authenticationStateManager.resumeParked()) == true else { return }
    navigationHandler.send(ScreenNavigation.resumed)
  }

  /// Whether the hidden list is open: process memory only, ended by the lock.
  public var hiddenReveal: HiddenReveal { single { HiddenReveal() } }

  public var appLockObserver: AppLockObserver {
    single {
      AppLockObserver(
        authenticationStateManager: authenticationStateManager,
        navigateToLogin: { [unowned self] in
          navigationHandler.navigateAndClearStack(Destinations.login)
        },
        parkScreens: { [unowned self] in navigationHandler.send(ScreenNavigation.parked) },
        resumeParked: { [unowned self] in await resumeParkedSession() },
        getAppLockTimeoutUseCase: GetAppLockTimeoutUseCase(securityRepository: securityRepository),
        backgroundStore: platform.appLockBackgroundStore,
        backgroundTime: UIKitAppLockBackgroundTime(), protectedData: platform.protectedData,
        receipts: deliveredReceipts, workHold: backupWorkHold,
        answeredCallHold: answeredCallHold)
    }
  }
}
