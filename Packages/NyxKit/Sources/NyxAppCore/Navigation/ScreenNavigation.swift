import FeatureAttachmentViewer
import FeatureChat
import FeatureChats
import FeatureGroups
import FeatureOnboarding

/// What each screen's navigation callback asks of the router: the `navigationHandler` calls of
/// nyx-android's screens and view models, which the iOS screens hand to their caller as callbacks
/// and events instead. One place, so the tests drive the same events the root view sends.
enum ScreenNavigation {
  /// Welcome's "Set up": the destination its view model picked (`navigate(destination)`).
  static func welcome(_ destination: WelcomeDestination) -> NavigationEvent {
    switch destination {
    case .pinCodeSetUp: .navigate(route: Destinations.pinCodeSetUp)
    case .login: .navigate(route: Destinations.login)
    }
  }

  /// The PIN is saved: `navigate(routeViewModel.nextRoute())`, which is the profile steps, or the
  /// restore screen the user chose on Welcome. A restore replaces the PIN screen on the stack
  /// (`popUpTo(PIN_CODE_SET_UP) { inclusive = true }`).
  static func pinSaved(_ route: PostPinRoute) -> NavigationEvent {
    switch route {
    case .privacyLevelSetup:
      .navigate(route: Destinations.privacyLevelSetup)
    case .restoreFile:
      .navigate(route: Destinations.restoreFile, options: restoreOptions)
    case .restoreTransfer:
      .navigate(route: Destinations.restoreTransfer, options: restoreOptions)
    }
  }

  private static let restoreOptions = NavOptions(
    popUpTo: .init(Destinations.pinCodeSetUp, inclusive: true))

  /// The privacy level is chosen: `navigate(next) { popUpTo(PRIVACY_LEVEL_SETUP) inclusive }`, where
  /// `next` is APPEARANCE_SETUP, or LINK_JOIN for a device joining an account.
  static func privacyLevelDone(_ next: PostPrivacyLevelRoute) -> NavigationEvent {
    .navigate(
      route: next == .linkJoin ? Destinations.linkJoin : Destinations.appearanceSetup,
      options: NavOptions(popUpTo: .init(Destinations.privacyLevelSetup, inclusive: true)))
  }

  /// The appearance is chosen: `navigate(BIOMETRICS) { popUpTo(APPEARANCE_SETUP) inclusive }`.
  static let appearanceDone = NavigationEvent.navigate(
    route: Destinations.biometrics,
    options: NavOptions(popUpTo: .init(Destinations.appearanceSetup, inclusive: true)))

  /// Biometrics is set up or skipped: `navigate(ABOUT_YOU) { popUpTo(BIOMETRICS) inclusive }`.
  static let biometricsDone = NavigationEvent.navigate(
    route: Destinations.aboutYou,
    options: NavOptions(popUpTo: .init(Destinations.biometrics, inclusive: true)))

  /// Setup or a restore is complete and there is a plan to offer: the subscription step.
  static let setupCompleted = NavigationEvent.navigateAndClearStack(
    route: Destinations.setupSubscription)

  /// The subscription step is over or has nothing to offer: `navigateAndClearStack(HOME)`.
  static let setupOfferDone = NavigationEvent.navigateAndClearStack(route: Destinations.home)

  /// Setup is complete but the session did not start: the login, where the PIN starts it. An iOS
  /// addition, as Android's session start opens no database that can fail.
  static let setupSessionFailed = NavigationEvent.navigateAndClearStack(route: Destinations.login)

  /// The PIN or biometrics unlocked the app: `navigateAndClearStack(HOME)`.
  static let loginSucceeded = NavigationEvent.navigateAndClearStack(route: Destinations.home)

  /// The PIN opened an install whose join to an account did not finish: it goes on to the join,
  /// not to the chats.
  static let joinPending = NavigationEvent.navigateAndClearStack(route: Destinations.linkJoin)

  /// The app locked: `AppLockObserver`'s `navigateAndClearStack(LOGIN)`.
  static let locked = NavigationEvent.navigateAndClearStack(route: Destinations.login)

  /// The session parked before the suspension: the login screen, with the screens kept aside.
  static let parked = NavigationEvent.parkToLogin

  /// The parked session resumed with no PIN: the screens it kept, or the chat list.
  static let resumed = NavigationEvent.restoreParked(fallback: Destinations.home)

  /// A conversation opens: `navigate(chatRoute(id))`, with the scanner left behind. The tabs open
  /// a chat from the home screen, where there is no scanner to leave; the scanner opens the chat
  /// of the contact it just connected, and Back from that chat goes to the list the user came
  /// from, not to a camera that has done its job (`popUpTo(NEW_CONTACT) { inclusive = true }`,
  /// which pops nothing when the scanner is not on the stack). iOS only: Android's Back returns to
  /// the scanner.
  static func openChat(_ conversationId: String) -> NavigationEvent {
    .navigate(
      route: Destinations.chatRoute(conversationId),
      options: NavOptions(popUpTo: .init(Destinations.newContact, inclusive: true)))
  }

  /// The Chats tab opens a search result: `navigate(chatRouteWithMessage(id, messageId))`.
  static func openChatAtMessage(_ conversationId: String, messageId: String) -> NavigationEvent {
    .navigate(
      route: Destinations.chatRouteWithMessage(conversationId: conversationId, messageId: messageId)
    )
  }

  /// The new chat of the Chats and Whistles tabs: `navigate(NEW_CONTACT) { launchSingleTop = true }`,
  /// so a double tap opens it once.
  static let newContact = NavigationEvent.navigate(
    route: Destinations.newContact, options: NavOptions(launchSingleTop: true))

  /// A waiting share opens "Share to" on top of wherever the user is, so Back returns there:
  /// `navigate(SHARE_TARGET) { launchSingleTop = true }`. Nothing is popped: a draft or a
  /// half-written report stays.
  static let shareTargetScreen = NavigationEvent.navigate(
    route: Destinations.shareTarget, options: NavOptions(launchSingleTop: true))

  /// What "Share to" asks for (`ShareTargetEvent`): the chat of the picked conversation in place
  /// of the picker, so Back from the chat leaves for the list, or its back.
  static func shareTarget(_ event: ShareTargetEvent) -> NavigationEvent {
    switch event {
    case .openChat(let conversationId):
      .navigate(
        route: Destinations.chatRoute(conversationId),
        options: NavOptions(popUpTo: .init(Destinations.shareTarget, inclusive: true)))
    case .navigateBack:
      .navigateUp
    }
  }

  /// The Whistles tab's directory: `navigate(ORG_DIRECTORY) { launchSingleTop = true }`.
  static let orgDirectory = NavigationEvent.navigate(
    route: Destinations.orgDirectory, options: NavOptions(launchSingleTop: true))

  /// The directory opens an organisation: `navigate(orgDetailRoute(id))`, single top.
  static func orgDetail(_ orgId: String) -> NavigationEvent {
    .navigate(route: Destinations.orgDetailRoute(orgId), options: NavOptions(launchSingleTop: true))
  }

  /// An organisation's "Start a whistle": `navigate(startWhistleRoute(id))`, single top.
  static func startWhistle(_ orgId: String) -> NavigationEvent {
    .navigate(
      route: Destinations.startWhistleRoute(orgId), options: NavOptions(launchSingleTop: true))
  }

  /// The whistle is open: its chat in place of the directory flow,
  /// `navigate(chatRoute(id)) { popUpTo(ORG_DIRECTORY) inclusive; launchSingleTop = true }`.
  static func whistleOpened(_ conversationId: String) -> NavigationEvent {
    .navigate(
      route: Destinations.chatRoute(conversationId),
      options: NavOptions(
        popUpTo: .init(Destinations.orgDirectory, inclusive: true), launchSingleTop: true))
  }

  /// Settings' Change PIN: `navigate(CHANGE_PIN) { launchSingleTop = true }`.
  static let changePin = NavigationEvent.navigate(
    route: Destinations.changePin, options: NavOptions(launchSingleTop: true))

  /// Settings' Duress PIN: `navigate(DURESS_PIN) { launchSingleTop = true }`.
  static let duressPin = NavigationEvent.navigate(
    route: Destinations.duressPin, options: NavOptions(launchSingleTop: true))

  /// Settings' Secret code: `navigate(HIDDEN_CODE) { launchSingleTop = true }`.
  /// Settings' Linked devices.
  static let linkedDevices = NavigationEvent.navigate(
    route: Destinations.linkedDevices, options: NavOptions(launchSingleTop: true))

  /// Settings' Presence check.
  static let presence = NavigationEvent.navigate(
    route: Destinations.presence, options: NavOptions(launchSingleTop: true))

  /// Settings' Delete account.
  static let deleteAccount = NavigationEvent.navigate(
    route: Destinations.deleteAccount, options: NavOptions(launchSingleTop: true))

  /// The paywall and the subscription screen.
  static let subscription = NavigationEvent.navigate(
    route: Destinations.subscription, options: NavOptions(launchSingleTop: true))

  /// The subscription screen's Family codes.
  static let familyCodes = NavigationEvent.navigate(
    route: Destinations.familyCodes, options: NavOptions(launchSingleTop: true))

  static let hiddenCode = NavigationEvent.navigate(
    route: Destinations.hiddenCode, options: NavOptions(launchSingleTop: true))

  /// The "Hidden chats" row of the chat-list search: `navigate(HIDDEN_CHATS) { launchSingleTop =
  /// true }`.
  static let hiddenChats = NavigationEvent.navigate(
    route: Destinations.hiddenChats, options: NavOptions(launchSingleTop: true))

  /// The hidden list opens a chat: `navigate(chatRoute(id))`.
  static func hiddenChatOpened(_ conversationId: String) -> NavigationEvent {
    .navigate(route: Destinations.chatRoute(conversationId))
  }

  /// The hidden list lost its reveal: `popUpTo(HIDDEN_CHATS) { inclusive = true }`.
  static let hiddenChatsClosed = NavigationEvent.popUpTo(
    route: Destinations.hiddenChats, inclusive: true)

  /// The "Archived" row under the chat list.
  static let archivedChats = NavigationEvent.navigate(
    route: Destinations.archivedChats, options: NavOptions(launchSingleTop: true))

  /// The "Archived" row under the Whistles list.
  static let archivedWhistles = NavigationEvent.navigate(
    route: Destinations.archivedWhistles, options: NavOptions(launchSingleTop: true))

  /// Settings' Advanced Tor row, and the whistle chat banner's "Connection settings":
  /// `navigate(TOR_SETTINGS) { launchSingleTop = true }`.
  static let torSettings = NavigationEvent.navigate(
    route: Destinations.torSettings, options: NavOptions(launchSingleTop: true))

  /// The Advanced row of the privacy level screen.
  static let torAdvanced = NavigationEvent.navigate(
    route: Destinations.torAdvanced, options: NavOptions(launchSingleTop: true))

  /// Settings' Create backup: `navigate(BACKUP_CREATE) { launchSingleTop = true }`.
  static let createBackup = NavigationEvent.navigate(
    route: Destinations.backupCreate, options: NavOptions(launchSingleTop: true))

  /// Settings' Transfer to a new phone: `navigate(TRANSFER_SEND) { launchSingleTop = true }`.
  static let sendTransfer = NavigationEvent.navigate(
    route: Destinations.transferSend, options: NavOptions(launchSingleTop: true))

  /// The transfer's "Use a backup file instead":
  /// `navigate(BACKUP_CREATE) { popUpTo(TRANSFER_SEND) { inclusive = true } }`.
  static let useFileInsteadOfTransfer = NavigationEvent.navigate(
    route: Destinations.backupCreate,
    options: NavOptions(popUpTo: .init(Destinations.transferSend, inclusive: true)))

  /// A device was linked: `navigateAndClearStack(HOME)`; a linked device is never offered plans.
  static let restoreDone = NavigationEvent.navigateAndClearStack(route: Destinations.home)

  /// A restore failed for good: `navigateAndClearStack(WELCOME)`.
  static let restoreFailed = NavigationEvent.navigateAndClearStack(route: Destinations.welcome)

  /// Settings' Storage, and the low-space banner's tap: `navigate(STORAGE) { launchSingleTop = true }`.
  static let storage = NavigationEvent.navigate(
    route: Destinations.storage, options: NavOptions(launchSingleTop: true))

  /// Settings' Licences row.
  static let licences = NavigationEvent.navigate(
    route: Destinations.licences, options: NavOptions(launchSingleTop: true))

  /// Settings' Send diagnostics row.
  static let diagnostics = NavigationEvent.navigate(
    route: Destinations.diagnostics, options: NavOptions(launchSingleTop: true))

  /// Storage opens one chat's storage: `navigate(storageChatRoute(id)) { launchSingleTop = true }`.
  static func storageChat(_ conversationId: String) -> NavigationEvent {
    .navigate(
      route: Destinations.storageChatRoute(conversationId),
      options: NavOptions(launchSingleTop: true))
  }

  /// A screen's back: `navigateUp()`.
  static let back = NavigationEvent.navigateUp

  /// What the chat asks for (`ChatEvent`).
  static func chat(_ event: ChatEvent) -> NavigationEvent {
    switch event {
    case .navigateBack:
      .navigateUp
    case .openTakenOverChat(let conversationId):
      .navigate(
        route: Destinations.chatRoute(conversationId), options: NavOptions(launchSingleTop: true))
    case .openGroupMembers(let groupId):
      .navigate(
        route: Destinations.groupMembersRoute(groupId), options: NavOptions(launchSingleTop: true))
    case .openAttachmentViewer(let conversationId, let attachmentId):
      .navigate(
        route: Destinations.attachmentViewerRoute(
          conversationId: conversationId, attachmentId: attachmentId, origin: .chat),
        options: NavOptions(launchSingleTop: true))
    case .openConversationMedia(let conversationId):
      .navigate(
        route: Destinations.conversationMediaRoute(conversationId),
        options: NavOptions(launchSingleTop: true))
    case .openTorSettings:
      Self.torSettings
    case .openSubscription:
      Self.subscription
    }
  }

  /// What the media screen asks for (`ConversationMediaEvent`): its back, `navigateUp()`, and the
  /// viewer on a picture or a video of the conversation, single top.
  static func conversationMedia(_ event: ConversationMediaEvent) -> NavigationEvent {
    switch event {
    case .navigateBack:
      .navigateUp
    case .openAttachmentViewer(let conversationId, let attachmentId):
      .navigate(
        route: Destinations.attachmentViewerRoute(
          conversationId: conversationId, attachmentId: attachmentId, origin: .gallery),
        options: NavOptions(launchSingleTop: true))
    }
  }

  /// The Calls tab opens the calls with one contact: single top, so a double tap opens it once.
  static func callInfo(_ conversationId: String) -> NavigationEvent {
    .navigate(
      route: Destinations.callInfoRoute(conversationId), options: NavOptions(launchSingleTop: true))
  }

  /// What the attachment viewer asks for (`AttachmentViewerEvent`): its back, `navigateUp()`, the
  /// chat under it, which takes what the viewer left for it, and the conversation's media screen.
  static func attachmentViewer(_ event: AttachmentViewerEvent) -> NavigationEvent {
    switch event {
    case .navigateBack: .navigateUp
    case .openChat(let conversationId):
      // Back to the chat that is open below, everything above it gone, so it is not pushed a
      // second time; with none below, the viewer is replaced by it
      .navigate(
        route: Destinations.chatRoute(conversationId),
        options: NavOptions(
          popUpTo: .init(Destinations.chatRouteWithMessagePattern),
          otherwisePopUpTo: .init(Destinations.attachmentViewerRoutePattern, inclusive: true),
          launchSingleTop: true))
    case .openConversationMedia(let conversationId):
      .navigate(
        route: Destinations.conversationMediaRoute(conversationId),
        options: NavOptions(launchSingleTop: true))
    }
  }

  /// What the member picker asks for (`GroupMembersEvent`).
  static func groupMembers(_ event: GroupMembersEvent) -> NavigationEvent {
    switch event {
    case .navigateBack:
      .navigateUp
    case .openGroupChat(let groupId):
      .navigate(
        route: Destinations.chatRoute(groupId),
        options: NavOptions(
          popUpTo: .init(Destinations.groupMembersRoutePattern, inclusive: true),
          launchSingleTop: true))
    }
  }

  /// The modal host opens a conversation, an accepted invitation's or a joined group's:
  /// `navigate(chatRoute(id)) { launchSingleTop = true }`, with the scanner left behind as in
  /// `openChat(_:)`: an invitation the scanner read is accepted in a modal over the scanner.
  static func modalOpenedChat(_ conversationId: String) -> NavigationEvent {
    .navigate(
      route: Destinations.chatRoute(conversationId),
      options: NavOptions(
        popUpTo: .init(Destinations.newContact, inclusive: true), launchSingleTop: true))
  }

  /// The modal host created a group: its member picker,
  /// `navigate(groupMembersRoute(id)) { launchSingleTop = true }`.
  static func modalCreatedGroup(_ groupId: String, sameMembersAs: String? = nil) -> NavigationEvent
  {
    .navigate(
      route: Destinations.groupMembersRoute(groupId, sameMembersAs: sameMembersAs),
      options: NavOptions(launchSingleTop: true))
  }
}
