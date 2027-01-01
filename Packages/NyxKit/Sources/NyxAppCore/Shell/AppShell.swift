import FeatureBackup
import FeatureChats
import FeatureContacts
import FeatureLock
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxPersistence
import NyxPush
import NyxShareCore
import Observation
import UIKit

/// The app's screens over the container: the router and the start destination, the app-wide modal
/// host, notification tap routing, the banner and the security warning, and the view models of the
/// screens on the back stack (`AppShell+Screens.swift`, `AppShell+ChatScreens.swift`). What nyx-android's `MainActivity`,
/// `AppContent` and `MainNavigation` hold, for the process.
///
/// Making it builds the view models of the root, which take their use cases over the container's
/// key-free members only; nothing derives a key, opens Navia or opens the database. `start()`
/// begins the start-destination check and the observers, once.
///
/// The session's database opens with the session, in the PIN's unlock step
/// (`AuthenticationStateManager`), and closes with the lock: the screens past the PIN are built
/// while the session is open (`isSessionOpen`), and until then draw the background alone.
@MainActor
@Observable
public final class AppShell {
  /// Opens `url` outside the app, and answers whether it opened.
  static let openInSystem: @Sendable (URL) async -> Bool = { @MainActor url in
    await UIApplication.shared.open(url)
  }

  public let container: AppContainer
  /// What the attachment viewer leaves for the chat under it.
  public let viewerChatRequests = ViewerChatRequests()
  public let router: AppRouter
  public let navigationViewModel: NavigationViewModel
  public let globalModalManager: GlobalModalManager
  public let notificationRouteHandler: NotificationRouteHandler
  /// The app's one notifier: the glass notice above everything, sheets included, shows what reaches it.
  public let notifier = InAppNotifier()
  public let banner: AppBannerViewModel
  /// The offer of Standard, over every screen past the PIN.
  public let standardOffer: StandardOfferViewModel
  /// The question about devices linked before maximum, over every screen past the PIN.
  public let relink: RelinkViewModel
  /// The way back from Standard, which the chat list shows.
  public let standardReturn: StandardReturnViewModel
  public let securityWarning: SecurityWarningViewModel
  /// Where an invite link opened from outside enters the app.
  public let inviteLinks: InviteLinkEntry
  /// The "Add <name>?" question for the invite link that waits, over every screen past the PIN.
  public let inviteConfirmation: InviteLinkConfirmation
  /// Whether the account moved to another phone, which blocks this one until it is erased
  /// (`SupersededScreen`): Android's `AppContent` holds the same view model.
  public let superseded: SupersededViewModel
  /// Whether the mediator asks for a newer build, which holds sending (`UpdateRequiredScreen`).
  public let updateRequired: UpdateRequiredViewModel
  /// Opens the App Store page of the app, nil while it has none.
  var openUpdate: (() -> Void)? {
    guard updateRequired.offersUpdate else { return nil }
    return { [updateRequired] in updateRequired.onUpdateClicked() }
  }

  /// Whether the session is authenticated: a PIN opened it, and no lock or logout ended it since.
  public private(set) var isAuthenticated = false

  /// Whether the app is locked, no session authenticated, as the screens still drawn while the
  /// lock takes the stack to the login read it: the QR scanner, the in-app camera and the
  /// attachment viewer.
  public var isAppLocked: Bool { !isAuthenticated }

  /// Whether the session's database is open, which the screens past the PIN draw only while it is
  /// (`sessionScreen(_:_:)`). The PIN opens it before the session turns authenticated, and the
  /// lock closes it, so it is open exactly while `isAuthenticated` is: the screens past the PIN
  /// are gone with the session, and the next PIN builds them over the database that reopened.
  public var isSessionOpen: Bool { isAuthenticated }

  @ObservationIgnored private var started = false
  /// Whether the scene has been active in this process: a notification tap before then started
  /// the app (Android's `handleStartingIntent`), and one after reached the running app
  /// (`onNewIntent`).
  @ObservationIgnored private(set) var hasBeenActive = false
  @ObservationIgnored private let observers = TaskBag()
  /// The job that takes a staged share, while one runs, and whether another request came in
  /// meanwhile. One job at a time, whoever asks, so a scene that turns active again and again
  /// leaves nothing behind in `observers`.
  @ObservationIgnored private var stagedShareClaim: Task<Void, Never>?
  @ObservationIgnored private var stagedShareClaimRequested = false

  /// How many long-lived observers the shell holds.
  var observerCount: Int { observers.count }
  @ObservationIgnored let log = NyxLog(.app)

  public init(container: AppContainer) {
    self.container = container
    let navigationHandler = container.navigationHandler
    router = AppRouter(navigationEvents: navigationHandler.navigationEvents)
    let authentication = container.authenticationStateManager
    navigationViewModel = NavigationViewModel(
      getStartDestination: GetStartDestinationUseCase(
        userRepository: container.userRepository, pinProtector: container.keyVault,
        joinMarker: container.joinMarker),
      protectedData: container.platform.protectedData,
      setSetupCompletedState: { authentication.setSetupCompletedState($0) })
    globalModalManager = GlobalModalManager(
      useCases: Self.modalUseCases(container),
      authenticationStateManager: authentication,
      navigationHandler: navigationHandler)
    notificationRouteHandler = NotificationRouteHandler(navigationHandler: navigationHandler)
    banner = AppBannerViewModel(
      errorHandler: container.errorHandler,
      qrErrorProvider: container.qrErrorProvider,
      notifier: notifier,
      // The repository starts its path monitor as it is made, so the banner makes it.
      observeConnection: { [unowned container] in
        ObserveConnectionIndicatorUseCase(
          webSocketRepository: container.webSocketRepository,
          networkConnectivityRepository: container.networkConnectivityRepository,
          observeSessionOpen: { container.authenticationStateManager.observeIsAuthenticated() },
          accountSupersededRepository: container.accountSupersededRepository,
          observeMainTorNotice: { container.observeMainTorNotice() })()
      },
      observeMainTorNotice: { [unowned container] in container.observeMainTorNotice() },
      observeClockFault: { [unowned container] in
        container.webSocketRepository.observeClockFault()
      },
      openTorSettings: { navigationHandler.send(ScreenNavigation.torSettings) })
    let reportLevel: @MainActor (L10nKey) -> Void = { [notifier] key in
      notifier.show(.levelFailure(key))
    }
    standardOffer = StandardOfferViewModel(
      observeOffer: { [unowned container] in container.observeStandardOffer() },
      keepWaiting: { [unowned container] in container.observeStandardOffer.keepWaiting() },
      switchToStandard: { [unowned container] in await container.switchToStandard() },
      openSettings: { navigationHandler.send(ScreenNavigation.torSettings) },
      report: reportLevel)
    relink = RelinkViewModel(
      sessionOpen: { [unowned container] in
        container.authenticationStateManager.observeIsAuthenticated()
      },
      levels: { [unowned container] in container.mediatorRouteRepository.observePrivacyLevel() },
      changing: { [unowned container] in container.setPrivacyLevel.switching() },
      unasked: { [unowned container] in try await container.session().relinkAtMaximum.unasked() },
      keep: { [unowned container] ids in try await container.session().relinkAtMaximum.keep(ids) },
      unlink: { [unowned container] ids in await container.setPrivacyLevel.unlinkAtMaximum(ids) },
      pinStepUp: PinStepUp(
        validatePin: ValidatePinUseCase(securityRepository: container.securityRepository)))
    standardReturn = StandardReturnViewModel(
      observeShown: { [unowned container] in container.observeStandardReturn() },
      drawn: { [unowned container] in container.observeStandardReturn.onDrawn() },
      goBack: { [unowned container] in await container.returnFromStandard() },
      report: reportLevel)
    updateRequired = UpdateRequiredViewModel(
      observeUpdateRequired: { [unowned container] in
        container.webSocketRepository.observeUpdateRequired()
      },
      storeURL: AppConstants.Update.appStoreURL, openURL: Self.openInSystem,
      globalErrorHandler: container.errorHandler)
    securityWarning = SecurityWarningViewModel(
      observeDeviceIntegrityUseCase: ObserveDeviceIntegrityUseCase(
        deviceIntegrityRepository: container.deviceIntegrityRepository),
      checkDeviceIntegrityUseCase: CheckDeviceIntegrityUseCase(
        deviceIntegrityRepository: container.deviceIntegrityRepository),
      acknowledgeDeviceIntegrityRiskUseCase: AcknowledgeDeviceIntegrityRiskUseCase(
        deviceIntegrityRepository: container.deviceIntegrityRepository),
      globalErrorHandler: container.errorHandler)
    inviteConfirmation = InviteLinkConfirmation(
      pendingInvites: container.pendingInviteStore,
      reportInvalid: { [unowned container] in
        container.qrErrorProvider.showQrError(.resource(.inviteLinkInvalid))
      })
    inviteLinks = InviteLinkEntry(
      store: container.pendingInviteStore, verifyLinks: container.pendingVerifyLinkStore,
      qrErrorProvider: container.qrErrorProvider)
    superseded = SupersededViewModel(
      observeSuperseded: ObserveAccountSupersededUseCase(
        repository: container.accountSupersededRepository),
      retireDevice: { [unowned container] in container.retireDevice() },
      globalErrorHandler: container.errorHandler)
    container.invitationPrompter.connect(globalModalManager)
    container.chatsDamagedNotice.connect { [globalModalManager] in
      globalModalManager.showChatsDamagedModal()
    }
    container.callMicrophone.connect {
      [notifier, microphone = container.callMicrophone] in
      notifier.show(
        Notice(
          tone: .error, title: L10n.string(.callPermissionMicrophone),
          action: NoticeAction(label: L10n.string(.callScreenPermissionOpen)) {
            microphone.openSettings()
          }, showsOverCalls: true))
    }
  }

  /// The modal host's use cases, each over the session, built when a modal needs it.
  private static func modalUseCases(_ app: AppContainer) -> GlobalModalUseCases {
    GlobalModalUseCases(
      acceptInvitation: { [unowned app] in
        let session = app.session()
        return AcceptInvitationUseCase(
          inviteRepository: session.inviteRepository,
          owePeerProfile: session.owePeerProfileUseCase)
      },
      generateInviteQrCode: { [unowned app] in
        GenerateInviteQrCodeWithRetryUseCase(
          inviteRepository: app.session().inviteRepository,
          qrCodeRenderer: app.qrCodeRenderer, requireConnection: app.requireConnection,
          relay: app.session().codeRelay)
      },
      createGroup: { [unowned app] in
        CreateGroupUseCase(
          groupRepository: app.session().groupRepository, requireConnection: app.requireConnection,
          defaultTimer: app.session().applyDefaultChatTimerUseCase,
          setGroupPicture: SetGroupPictureUseCase(
            controlOutbox: app.session().controlOutboxRepository,
            flush: app.session().flushControlOutboxUseCase))
      },
      acceptGroupInvite: { [unowned app] in
        AcceptGroupInviteUseCase(
          groupRepository: app.session().groupRepository,
          userRepository: app.userRepository, requireConnection: app.requireConnection)
      },
      rejectGroupInvite: { [unowned app] in
        RejectGroupInviteUseCase(groupRepository: app.session().groupRepository)
      },
      getPendingGroupInvites: { [unowned app] in
        GetPendingGroupInvitesUseCase(groupRepository: app.session().groupRepository)
      },
      observePendingInvitations: { [unowned app] in
        ObservePendingInvitationsUseCase(inviteRepository: app.session().inviteRepository)
      },
      dismissPendingInvitation: { [unowned app] in
        DismissPendingInvitationUseCase(inviteRepository: app.session().inviteRepository)
      },
      relay: { [unowned app] in app.session().codeRelay })
  }

  /// Starts the router, the start-destination check, the modal host, the banner and the security
  /// warning's observers, once: what composing `AppContent` and `MainNavigation` starts.
  public func start() {
    guard !started else { return }
    started = true
    router.start()
    globalModalManager.start()
    banner.start()
    securityWarning.start()
    navigationViewModel.start()
    followStartDestination()
    followWaitingInvite()
    followWaitingShare()
    // A share made from inside Nyx finds the app active already
    inviteLinks.onShareLink = { [weak self] in self?.requestStagedShareClaim() }
    let authenticated = container.authenticationStateManager.observeIsAuthenticated()
    observers.add(
      Task { @MainActor [weak self] in
        for await isAuthenticated in authenticated {
          self?.isAuthenticated = isAuthenticated
          // A share the extension staged while the app was locked is taken once the PIN opens,
          // by a job of its own: the next change of the session is not held up behind it
          if isAuthenticated {
            self?.requestStagedShareClaim()
          }
        }
      })
  }

  /// Opens the stack on the start destination once the check answers: the `NavHost` composed
  /// with `startDestination`.
  private func followStartDestination() {
    withObservationTracking {
      if let route = navigationViewModel.startDestination {
        router.setStartDestination(route)
        // Nobody is signed up: whatever the extension staged is not for an account
        if navigationViewModel.hasNoAccount, let inbox = container.shareInbox {
          Task.detached { inbox.discardAll() }
        }
      }
    } onChange: { [weak self] in
      Task { @MainActor in self?.followStartDestination() }
    }
  }

  /// Follows the invite link that waits in memory (`PendingInviteStore`), and asks about it.
  private func followWaitingInvite() {
    let confirmation = inviteConfirmation
    observers.add(Task { @MainActor in await confirmation.observe() })
  }

  /// The invite question to show now: the one that waits, once the user is past onboarding and
  /// the PIN, and over whatever screen is on top. It asks the store at the time, which forgets a
  /// link that lapsed while nothing read it. `link` is read first: the store is not observable, so
  /// a screen drawn while nothing waited is redrawn only by the change to `link`.
  public var inviteQuestion: LinkConfirm? {
    guard let link = inviteConfirmation.link, router.isPastOnboarding,
      container.pendingInviteStore.isWaiting
    else { return nil }
    return link
  }

  /// Follows the share that waits in memory for the user to pick a conversation
  /// (`PendingShareStore`), and opens the picker.
  private func followWaitingShare() {
    let waiting = container.pendingShareStore.awaitingTarget
    observers.add(
      Task { @MainActor [weak self] in
        for await _ in waiting {
          self?.openShareTargetIfNeeded()
        }
      })
  }

  /// Opens "Share to" on top of the current screen while a share waits for its conversation and
  /// the user is past onboarding and the lock (`ShareTargetGate`). Nothing is popped. The shell
  /// calls it as a share arrives and the screen on top changes; a share that arrived before then
  /// waits. It asks the store at the time, which forgets a share that lapsed while nothing read
  /// it.
  public func openShareTargetIfNeeded() {
    let route = router.stack?.current?.destination.pattern
    guard
      ShareTargetGate.shouldOpen(
        shareWaiting: container.pendingShareStore.isAwaitingTarget, route: route)
    else { return }
    container.navigationHandler.send(ScreenNavigation.shareTargetScreen)
  }

  /// Takes what the share extension staged, when the session is signed in.
  func claimStagedShare() async {
    await container.stagedShareIntake.claimIfNeeded()
  }

  /// Asks for a claim of the staged share, which runs as a job of its own. A request that comes
  /// while a claim runs makes it run once more when it ends, since the session may have been
  /// signed in only after that claim looked.
  private func requestStagedShareClaim() {
    stagedShareClaimRequested = true
    guard stagedShareClaim == nil else { return }
    stagedShareClaim = Task { @MainActor [weak self] in
      while let self, self.stagedShareClaimRequested, !Task.isCancelled {
        self.stagedShareClaimRequested = false
        await self.claimStagedShare()
      }
      self?.stagedShareClaim = nil
    }
  }

  /// The scene is active: the first time, a later notification tap reaches the running app. A
  /// start check that could not decide runs again, and a share the extension staged is taken now,
  /// when the session is signed in.
  public func sceneBecameActive() {
    hasBeenActive = true
    navigationViewModel.sceneBecameActive()
    requestStagedShareClaim()
  }

  /// A tap on the backup reminder (`UNUserNotificationCenterDelegate`): leaves the request to open
  /// Create backup, which the main screen takes once the PIN is past
  /// (`PendingBackupRequestStore`). It routes nothing itself, so a tap on a locked app opens Create
  /// backup after the PIN, and one on the open app opens it at once. Android's trampoline activity
  /// does the same on its own.
  public func handleBackupReminderTap() {
    container.pendingBackupRequestStore.offer()
  }

  /// A tap on a notification of `categoryIdentifier`: the backup reminder's goes to
  /// `handleBackupReminderTap()`, the reminder of a note's to the note's chat, and every other one
  /// to `handleNotificationTap(_:)`, by its kind. The category alone tells them apart, so the
  /// `userInfo` of another app's notification, or a forged one, never opens Create backup.
  ///
  /// - Returns: whether the notification had a route.
  @discardableResult
  public func handleNotificationTap(
    categoryIdentifier: String, userInfo: [AnyHashable: Any]
  ) -> Bool {
    switch categoryIdentifier {
    case ShareHandoff.categoryIdentifier:
      // Nothing to route: the scene's activation takes the staged share once the PIN is past
      return true
    case BackupReminderNotifierImpl.categoryIdentifier:
      handleBackupReminderTap()
      return true
    case NoteReminderSchedulerImpl.categoryIdentifier:
      return notificationRouteHandler.handleReminder(userInfo, appIsRunning: hasBeenActive)
    default:
      return handleNotificationTap(userInfo)
    }
  }

  /// Whether the chat of a reminder's note can be opened from a tap: it exists and is not hidden.
  /// A hidden chat opens only from the search by the secret code, and a reminder delivered before
  /// the chat was hidden, or before a wipe, still names its chat.
  func canOpenReminderChat(_ conversationId: String) async -> Bool {
    let chat = try? await container.session().conversationStore.getConversationById(conversationId)
    return chat.map { !$0.isHidden && $0.type != ConversationType.whistle.rawValue } ?? false
  }

  /// Opens the group's chat over the chat list, unless the person is on another screen. In an app
  /// that locked during the call the chat waits for the PIN.
  func openChat(afterCallIn groupId: String) {
    guard
      container.authenticationStateManager.isLocked
        || router.stack?.routes == [Destinations.home]
    else { return }
    notificationRouteHandler.openChat(groupId)
  }

  /// The same for the chat of a one-to-one call, unless its contact is gone or blocked. A locked app
  /// cannot read that.
  func openChat(afterCallWith conversationId: String) async {
    if container.authenticationStateManager.isLocked {
      return openChat(afterCallIn: conversationId)
    }
    let peer = try? await container.session().callStore.callPeer(conversationID: conversationId)
    if peer != nil { openChat(afterCallIn: conversationId) }
  }

  /// The chat the generic "New message" is about: the one visible chat with an unread message
  /// (`FindUnreadChatUseCase`).
  func soleUnreadChat() async -> String? {
    guard let session = try? await container.session() else { return nil }
    return await FindUnreadChatUseCase(messages: session.messageRepository)()
  }

  /// Opens Create backup each time the backup reminder was tapped, for as long as the task runs:
  /// the main screen runs it while the session is open, so a tap on a locked app opens Create
  /// backup after the PIN, and one on the open app opens it at once. The request is claimed once,
  /// and one older than its hour is forgotten (`PendingBackupRequestStore`): Android's
  /// `MainScreen` effect, with the same `launchSingleTop`.
  public func openBackupWhenRequested() async {
    let requests = container.pendingBackupRequestStore
    for await requested in requests.awaiting where requested && requests.claim() {
      container.navigationHandler.send(ScreenNavigation.createBackup)
    }
  }

  /// A tap on one of the app's notifications (`UNUserNotificationCenterDelegate`): the list it
  /// announced, the chat list or the Whistles tab. A tap that started the app asks for its tab
  /// only, which the main screen shows past the PIN; one that reaches the running app also brings
  /// the main screen forward when it is on the stack. A tap on anything else changes nothing.
  @discardableResult
  public func handleNotificationTap(_ userInfo: [AnyHashable: Any]) -> Bool {
    hasBeenActive
      ? notificationRouteHandler.handle(userInfo)
      : notificationRouteHandler.handleStartingNotification(userInfo)
  }
}
