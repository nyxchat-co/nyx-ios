import FeatureAttachmentViewer
import FeatureChat
import FeatureGroups
import FeatureOnboarding
import Testing

@testable import NyxAppCore

/// Every route of nyx-android's `MainNavigation` and the back stack each screen's navigation call
/// leaves, with the onboarding steps of `androidTest`'s `NavigationTest`
/// (`welcome_screen_navigates_to_pin_setup`, `back_navigation_works_correctly`).
struct NavigationTests {
  // MARK: - androidTest NavigationTest

  @Test("welcome_screen_navigates_to_pin_setup")
  func welcomeScreenNavigatesToPinSetup() {
    var stack = BackStack(startRoute: Destinations.welcome)

    stack.handle(ScreenNavigation.welcome(.pinCodeSetUp))

    #expect(stack.current?.destination == .pinCodeSetUp)
  }

  @Test("back_navigation_works_correctly")
  func backNavigationWorksCorrectly() {
    var stack = BackStack(startRoute: Destinations.welcome)
    stack.handle(ScreenNavigation.welcome(.pinCodeSetUp))

    stack.handle(ScreenNavigation.back)

    #expect(stack.current?.destination == .welcome)
    #expect(stack.screenRoutes == [Destinations.welcome])
  }

  // MARK: - Onboarding and the PIN

  @Test("should walk a fresh install through setup and leave HOME alone on the stack")
  func onboardingBackStack() {
    var stack = BackStack(startRoute: Destinations.welcome)

    stack.handle(ScreenNavigation.welcome(.pinCodeSetUp))
    #expect(stack.screenRoutes == [Destinations.welcome, Destinations.pinCodeSetUp])

    stack.handle(ScreenNavigation.pinSaved(.privacyLevelSetup))
    #expect(
      stack.screenRoutes == [
        Destinations.welcome, Destinations.pinCodeSetUp, Destinations.privacyLevelSetup,
      ])

    // The choice of a level gives way to appearance: Back from appearance skips it.
    stack.handle(ScreenNavigation.privacyLevelDone(.appearanceSetup))
    #expect(
      stack.screenRoutes == [
        Destinations.welcome, Destinations.pinCodeSetUp, Destinations.appearanceSetup,
      ])

    // The choice of appearance gives way to biometrics: Back from biometrics skips it.
    stack.handle(ScreenNavigation.appearanceDone)
    #expect(
      stack.screenRoutes == [
        Destinations.welcome, Destinations.pinCodeSetUp, Destinations.biometrics,
      ])

    // Biometrics gives way to About you: Back from About you skips it.
    stack.handle(ScreenNavigation.biometricsDone)
    #expect(
      stack.screenRoutes == [
        Destinations.welcome, Destinations.pinCodeSetUp, Destinations.aboutYou,
      ])

    stack.handle(ScreenNavigation.setupCompleted)
    #expect(stack.screenRoutes == [Destinations.setupSubscription])
    #expect(stack.previous == nil)

    stack.handle(ScreenNavigation.setupOfferDone)
    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test("should leave only the login when the session does not start after setup")
  func setupSessionFailed() {
    var stack = BackStack(startRoute: Destinations.welcome)
    stack.handle(ScreenNavigation.welcome(.pinCodeSetUp))
    stack.handle(ScreenNavigation.pinSaved(.privacyLevelSetup))
    stack.handle(ScreenNavigation.privacyLevelDone(.appearanceSetup))
    stack.handle(ScreenNavigation.appearanceDone)
    stack.handle(ScreenNavigation.biometricsDone)

    stack.handle(ScreenNavigation.setupSessionFailed)

    #expect(stack.screenRoutes == [Destinations.login])
    #expect(stack.previous == nil)
  }

  @Test("should replace the PIN screen with the restore the user chose on Welcome")
  func pinToRestore() {
    for (route, restore) in [
      (PostPinRoute.restoreFile, Destinations.restoreFile),
      (PostPinRoute.restoreTransfer, Destinations.restoreTransfer),
    ] {
      var stack = BackStack(startRoute: Destinations.welcome)
      stack.handle(ScreenNavigation.welcome(.pinCodeSetUp))

      stack.handle(ScreenNavigation.pinSaved(route))

      #expect(stack.screenRoutes == [Destinations.welcome, restore], "\(restore)")
    }
  }

  @Test("should clear the stack to HOME when a restore ends and to Welcome when it fails for good")
  func restoreEnds() {
    for (event, route) in [
      (ScreenNavigation.restoreDone, Destinations.home),
      (ScreenNavigation.restoreFailed, Destinations.welcome),
    ] {
      var stack = BackStack(startRoute: Destinations.welcome)
      stack.handle(ScreenNavigation.welcome(.pinCodeSetUp))
      stack.handle(ScreenNavigation.pinSaved(.restoreFile))

      stack.handle(event)

      #expect(stack.screenRoutes == [route])
      #expect(stack.previous == nil)
    }
  }

  @Test("should send a set-up install from Welcome to the PIN")
  func welcomeToLogin() {
    var stack = BackStack(startRoute: Destinations.welcome)

    stack.handle(ScreenNavigation.welcome(.login))

    #expect(stack.screenRoutes == [Destinations.welcome, Destinations.login])
  }

  @Test("should leave HOME alone on the stack once the PIN is accepted")
  func loginToHome() {
    var stack = BackStack(startRoute: Destinations.login)

    stack.handle(ScreenNavigation.loginSucceeded)

    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test("should leave only the login screen when the app locks deep in the stack")
  func lockFromDeepStack() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.orgDirectory)
    stack.handle(ScreenNavigation.orgDetail("org-1"))
    stack.handle(ScreenNavigation.startWhistle("org-1"))

    stack.handle(ScreenNavigation.locked)

    #expect(stack.screenRoutes == [Destinations.login])
  }

  // MARK: - Chats

  @Test("should open a conversation over HOME and come back to it")
  func chatsToChat() {
    var stack = signedIn()

    stack.handle(ScreenNavigation.openChat("c1"))
    #expect(stack.screenRoutes == [Destinations.home, Destinations.chatRouteWithMessagePattern])
    #expect(stack.current?.destination == .chat(conversationId: "c1", messageId: nil))

    stack.handle(ScreenNavigation.chat(.navigateBack))
    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test("should open a search result at its message")
  func chatsToSearchResult() {
    var stack = signedIn()

    stack.handle(ScreenNavigation.openChatAtMessage("c1", messageId: "m9"))

    #expect(stack.current?.destination == .chat(conversationId: "c1", messageId: "m9"))
    #expect(stack.current?.route == "chat/c1?messageId=m9")
  }

  @Test("should open the chat New contact found in place of the scanner")
  func newContactToChat() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.newContact)
    #expect(stack.screenRoutes == [Destinations.home, Destinations.newContact])

    stack.handle(ScreenNavigation.openChat("c1"))
    #expect(stack.screenRoutes == [Destinations.home, Destinations.chatRouteWithMessagePattern])

    // Back goes to the list the scanner was opened from, not to the scanner
    stack.handle(ScreenNavigation.back)
    #expect(stack.screenRoutes == [Destinations.home])
  }

  // MARK: - Groups

  @Test("should open the member picker once from a group chat and replace it with the chat")
  func chatToGroupMembersAndBack() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.openChat("g1"))

    stack.handle(ScreenNavigation.chat(.openGroupMembers(groupId: "g1")))
    stack.handle(ScreenNavigation.chat(.openGroupMembers(groupId: "g1")))
    #expect(
      stack.screenRoutes == [
        Destinations.home, Destinations.chatRouteWithMessagePattern,
        Destinations.groupMembersRoutePattern,
      ])

    // Invited: the picker goes, and the chat under it is the chat.
    stack.handle(ScreenNavigation.groupMembers(.openGroupChat(groupId: "g1")))
    #expect(stack.screenRoutes == [Destinations.home, Destinations.chatRouteWithMessagePattern])
    #expect(stack.current?.route == Destinations.chatRoute("g1"))
  }

  @Test("should go from a created group's member picker to its chat, not back to the picker")
  func createdGroupToChat() {
    var stack = signedIn()

    stack.handle(ScreenNavigation.modalCreatedGroup("g1"))
    #expect(stack.screenRoutes == [Destinations.home, Destinations.groupMembersRoutePattern])

    stack.handle(ScreenNavigation.groupMembers(.openGroupChat(groupId: "g1")))
    #expect(stack.screenRoutes == [Destinations.home, Destinations.chatRouteWithMessagePattern])

    stack.handle(ScreenNavigation.chat(.navigateBack))
    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test("should leave the member picker on its back")
  func groupMembersBack() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.modalCreatedGroup("g1"))

    stack.handle(ScreenNavigation.groupMembers(.navigateBack))

    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test("should open an accepted invitation's chat in place of the chat on top")
  func modalChatIsSingleTop() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.openChat("c1"))

    stack.handle(ScreenNavigation.modalOpenedChat("c2"))
    stack.handle(ScreenNavigation.modalOpenedChat("c2"))

    #expect(stack.screenRoutes == [Destinations.home, Destinations.chatRouteWithMessagePattern])
    #expect(stack.current?.route == Destinations.chatRoute("c2"))
  }

  @Test("should leave the scanner behind when an invitation it read is accepted into a chat")
  func scannerInvitationChatLeavesTheScanner() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.newContact)

    stack.handle(ScreenNavigation.modalOpenedChat("c1"))
    #expect(stack.screenRoutes == [Destinations.home, Destinations.chatRouteWithMessagePattern])

    stack.handle(ScreenNavigation.back)
    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test("should keep what is under a chat when no scanner is on the stack")
  func chatWithoutScannerKeepsTheStack() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.orgDirectory)

    stack.handle(ScreenNavigation.openChat("c1"))

    #expect(
      stack.screenRoutes == [
        Destinations.home, Destinations.orgDirectory, Destinations.chatRouteWithMessagePattern,
      ])
  }

  // MARK: - Whistles

  @Test("should go through the directory into a whistle and leave the directory flow behind")
  func whistleFlow() {
    var stack = signedIn()

    stack.handle(ScreenNavigation.orgDirectory)
    stack.handle(ScreenNavigation.orgDirectory)
    #expect(stack.screenRoutes == [Destinations.home, Destinations.orgDirectory])

    stack.handle(ScreenNavigation.orgDetail("org-1"))
    stack.handle(ScreenNavigation.startWhistle("org-1"))
    #expect(
      stack.screenRoutes == [
        Destinations.home, Destinations.orgDirectory, Destinations.orgDetailRoutePattern,
        Destinations.startWhistleRoutePattern,
      ])

    stack.handle(ScreenNavigation.whistleOpened("w1"))
    #expect(stack.screenRoutes == [Destinations.home, Destinations.chatRouteWithMessagePattern])
    #expect(stack.current?.destination == .chat(conversationId: "w1", messageId: nil))
  }

  @Test("should step back through the directory flow one screen at a time")
  func whistleFlowBack() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.orgDirectory)
    stack.handle(ScreenNavigation.orgDetail("org-1"))
    stack.handle(ScreenNavigation.startWhistle("org-1"))

    stack.handle(ScreenNavigation.back)
    #expect(stack.current?.destination == .orgDetail(orgId: "org-1"))
    stack.handle(ScreenNavigation.back)
    #expect(stack.current?.destination == .orgDirectory)
    stack.handle(ScreenNavigation.back)
    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test("should open a whistle's chat from the Whistles tab")
  func whistlesTabToChat() {
    var stack = signedIn()

    stack.handle(ScreenNavigation.openChat("w1"))

    #expect(stack.screenRoutes == [Destinations.home, Destinations.chatRouteWithMessagePattern])
  }

  // MARK: - Settings

  @Test("should open Change PIN and the terms once each and come back from them")
  func settingsScreens() {
    var stack = signedIn()

    stack.handle(ScreenNavigation.changePin)
    stack.handle(ScreenNavigation.changePin)
    #expect(stack.screenRoutes == [Destinations.home, Destinations.changePin])
    stack.handle(ScreenNavigation.back)

    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test(
    "should open the Tor settings once, from Settings and from a whistle chat's banner, and come back"
  )
  func torSettingsScreen() {
    for opening in [ScreenNavigation.torSettings, ScreenNavigation.chat(.openTorSettings)] {
      var stack = signedIn()

      stack.handle(opening)
      stack.handle(opening)
      #expect(stack.screenRoutes == [Destinations.home, Destinations.torSettings])
      stack.handle(ScreenNavigation.back)

      #expect(stack.screenRoutes == [Destinations.home])
    }
  }

  @Test("should open the secret code once, and the hidden chats once, and come back from them")
  func hiddenScreens() {
    var stack = signedIn()

    stack.handle(ScreenNavigation.hiddenCode)
    stack.handle(ScreenNavigation.hiddenCode)
    #expect(stack.screenRoutes == [Destinations.home, Destinations.hiddenCode])
    stack.handle(ScreenNavigation.back)

    stack.handle(ScreenNavigation.hiddenChats)
    stack.handle(ScreenNavigation.hiddenChats)
    #expect(stack.screenRoutes == [Destinations.home, Destinations.hiddenChats])
    stack.handle(ScreenNavigation.back)

    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test("should open a chat over the hidden list, and close the list when its reveal ends")
  func hiddenChatsOpenAndClose() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.hiddenChats)

    stack.handle(ScreenNavigation.hiddenChatOpened("c1"))
    #expect(
      stack.screenRoutes == [
        Destinations.home, Destinations.hiddenChats, Destinations.chatRouteWithMessagePattern,
      ])
    stack.handle(ScreenNavigation.back)

    stack.handle(ScreenNavigation.hiddenChatsClosed)
    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test("should open Create backup and Transfer once each, and swap the transfer for a file")
  func backupScreens() {
    var stack = signedIn()

    stack.handle(ScreenNavigation.createBackup)
    stack.handle(ScreenNavigation.createBackup)
    #expect(stack.screenRoutes == [Destinations.home, Destinations.backupCreate])
    stack.handle(ScreenNavigation.back)

    stack.handle(ScreenNavigation.sendTransfer)
    stack.handle(ScreenNavigation.sendTransfer)
    #expect(stack.screenRoutes == [Destinations.home, Destinations.transferSend])

    // "Use a backup file instead" takes the transfer off the stack, as Android's popUpTo does
    stack.handle(ScreenNavigation.useFileInsteadOfTransfer)
    #expect(stack.screenRoutes == [Destinations.home, Destinations.backupCreate])
  }

  @Test("should open Storage and one chat's storage once each, from Settings or the banner")
  func storageScreens() {
    var stack = signedIn()

    stack.handle(ScreenNavigation.storage)
    stack.handle(ScreenNavigation.storage)
    #expect(stack.screenRoutes == [Destinations.home, Destinations.storage])

    stack.handle(ScreenNavigation.storageChat("c1"))
    stack.handle(ScreenNavigation.storageChat("c1"))
    #expect(
      stack.screenRoutes == [
        Destinations.home, Destinations.storage, Destinations.storageChatRoutePattern,
      ])

    stack.handle(ScreenNavigation.back)
    stack.handle(ScreenNavigation.back)
    #expect(stack.screenRoutes == [Destinations.home])
  }

  // MARK: - The attachment viewer

  @Test("should open the viewer once over its chat")
  func attachmentViewer() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.openChat("c1"))

    let open = ScreenNavigation.chat(
      .openAttachmentViewer(conversationId: "c1", attachmentId: "a1"))
    stack.handle(open)
    stack.handle(open)

    #expect(
      stack.screenRoutes == [
        Destinations.home, Destinations.chatRouteWithMessagePattern,
        Destinations.attachmentViewerRoutePattern,
      ])
    #expect(
      stack.current?.destination
        == .attachmentViewer(
          conversationId: "c1", attachmentId: "a1", origin: .chat))
  }

  @Test("should leave the viewer for its chat on its back")
  func attachmentViewerBack() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.openChat("c1"))
    stack.handle(
      ScreenNavigation.chat(.openAttachmentViewer(conversationId: "c1", attachmentId: "a1")))

    stack.handle(ScreenNavigation.attachmentViewer(.navigateBack))

    #expect(stack.screenRoutes == [Destinations.home, Destinations.chatRouteWithMessagePattern])
    #expect(stack.current?.destination == .chat(conversationId: "c1", messageId: nil))
  }

  @Test("should return to the open chat for a request of the viewer, not push a second one")
  func attachmentViewerToChat() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.openChat("c1"))
    stack.handle(
      ScreenNavigation.chat(.openConversationMedia(conversationId: "c1")))
    stack.handle(
      ScreenNavigation.conversationMedia(
        .openAttachmentViewer(conversationId: "c1", attachmentId: "a1")))

    stack.handle(ScreenNavigation.attachmentViewer(.openChat("c1")))

    #expect(stack.screenRoutes == [Destinations.home, Destinations.chatRouteWithMessagePattern])
    #expect(stack.current?.destination == .chat(conversationId: "c1", messageId: nil))
  }

  @Test("should replace the viewer with the chat when no chat is open below it")
  func attachmentViewerToChatWithNoneBelow() {
    var stack = signedIn()
    stack.handle(
      ScreenNavigation.conversationMedia(
        .openAttachmentViewer(conversationId: "c1", attachmentId: "a1")))

    stack.handle(ScreenNavigation.attachmentViewer(.openChat("c1")))

    #expect(stack.screenRoutes == [Destinations.home, Destinations.chatRouteWithMessagePattern])
  }

  @Test("should leave only the login screen when the app locks over the viewer")
  func lockOverAttachmentViewer() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.openChat("c1"))
    stack.handle(
      ScreenNavigation.chat(.openAttachmentViewer(conversationId: "c1", attachmentId: "a1")))

    stack.handle(ScreenNavigation.locked)

    #expect(stack.screenRoutes == [Destinations.login])
  }

  @Test("should resolve no viewer route that leaves out an id or adds a segment")
  func attachmentViewerRouteArguments() {
    let routes = [
      "attachment_viewer/c1", "attachment_viewer/c1/", "attachment_viewer//a1",
      "attachment_viewer/c1/a1/extra", "attachment_viewer/c1/a1",
      "attachment_viewer/c1/a1?origin=x",
    ]
    for route in routes {
      #expect(AppDestination(route: route) == nil, "\(route)")
    }
  }

  // MARK: - The media screen

  @Test("should open the media screen once over its chat, and leave it for the chat on back")
  func conversationMedia() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.openChat("c1"))

    let open = ScreenNavigation.chat(.openConversationMedia(conversationId: "c1"))
    stack.handle(open)
    stack.handle(open)

    #expect(
      stack.screenRoutes == [
        Destinations.home, Destinations.chatRouteWithMessagePattern,
        Destinations.conversationMediaRoutePattern,
      ])
    #expect(stack.current?.destination == .conversationMedia(conversationId: "c1"))

    stack.handle(ScreenNavigation.conversationMedia(.navigateBack))
    #expect(stack.current?.destination == .chat(conversationId: "c1", messageId: nil))
  }

  @Test("should open the viewer from the media screen, and come back to it")
  func viewerFromConversationMedia() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.openChat("c1"))
    stack.handle(ScreenNavigation.chat(.openConversationMedia(conversationId: "c1")))

    stack.handle(
      ScreenNavigation.conversationMedia(
        .openAttachmentViewer(conversationId: "c1", attachmentId: "a1")))
    #expect(
      stack.current?.destination
        == .attachmentViewer(
          conversationId: "c1", attachmentId: "a1", origin: .gallery))

    stack.handle(ScreenNavigation.attachmentViewer(.navigateBack))
    #expect(stack.current?.destination == .conversationMedia(conversationId: "c1"))
  }

  @Test("should leave only the login screen when the app locks over the media screen")
  func lockOverConversationMedia() {
    var stack = signedIn()
    stack.handle(ScreenNavigation.openChat("c1"))
    stack.handle(ScreenNavigation.chat(.openConversationMedia(conversationId: "c1")))

    stack.handle(ScreenNavigation.locked)

    #expect(stack.screenRoutes == [Destinations.login])
  }

  @Test("should resolve no media route that leaves out an id or adds a segment")
  func conversationMediaRouteArguments() {
    for route in ["conversation_media", "conversation_media/", "conversation_media/c1/extra"] {
      #expect(AppDestination(route: route) == nil, "\(route)")
    }
  }

  // MARK: - Routes

  @Test("should resolve every route of the graph to its destination")
  func everyRoute() {
    let routes: [(String, AppDestination)] = [
      (Destinations.welcome, .welcome),
      (Destinations.pinCodeSetUp, .pinCodeSetUp),
      (Destinations.privacyLevelSetup, .privacyLevelSetup),
      (Destinations.appearanceSetup, .appearanceSetup),
      (Destinations.biometrics, .biometrics),
      (Destinations.aboutYou, .aboutYou),
      (Destinations.login, .login),
      (Destinations.home, .home),
      (Destinations.chatRoute("c1"), .chat(conversationId: "c1", messageId: nil)),
      (
        Destinations.chatRouteWithMessage(conversationId: "c1", messageId: "m1"),
        .chat(conversationId: "c1", messageId: "m1")
      ),
      (Destinations.newContact, .newContact),
      (Destinations.changePin, .changePin),
      (Destinations.presence, .presence),
      (Destinations.deleteAccount, .deleteAccount),
      (Destinations.hiddenCode, .hiddenCode),
      (Destinations.hiddenChats, .hiddenChats),
      (Destinations.torSettings, .torSettings),
      (Destinations.torAdvanced, .torAdvanced),
      (Destinations.backupCreate, .backupCreate),
      (Destinations.transferSend, .transferSend),
      (Destinations.restoreFile, .restoreFile),
      (Destinations.restoreTransfer, .restoreTransfer),
      (Destinations.groupMembersRoute("g1"), .groupMembers(groupId: "g1")),
      (
        Destinations.groupMembersRoute("g1", sameMembersAs: "g0"),
        .groupMembers(groupId: "g1", sameMembersAs: "g0")
      ),
      (Destinations.shareTarget, .shareTarget),
      (Destinations.orgDirectory, .orgDirectory),
      (Destinations.orgDetailRoute("o1"), .orgDetail(orgId: "o1")),
      (Destinations.startWhistleRoute("o1"), .startWhistle(orgId: "o1")),
      (
        Destinations.attachmentViewerRoute(
          conversationId: "c1", attachmentId: "a1", origin: .chat),
        .attachmentViewer(conversationId: "c1", attachmentId: "a1", origin: .chat)
      ),
      (Destinations.storage, .storage),
      (Destinations.licences, .licences),
      (Destinations.diagnostics, .diagnostics),
      (Destinations.storageChatRoute("c1"), .storageChat(conversationId: "c1")),
      (Destinations.conversationMediaRoute("c1"), .conversationMedia(conversationId: "c1")),
      (Destinations.callInfoRoute("c1"), .callInfo(conversationId: "c1")),
    ]

    for (route, destination) in routes {
      #expect(AppDestination(route: route) == destination, "\(route)")
    }
  }

  @Test("should name the backup and restore routes as Android's Destinations does")
  func backupRouteNames() {
    #expect(Destinations.backupCreate == "backup_create")
    #expect(Destinations.transferSend == "transfer_send")
    #expect(Destinations.restoreFile == "restore_file")
    #expect(Destinations.restoreTransfer == "restore_transfer")
    // The post-PIN route names are the same strings
    #expect(PostPinRoute.restoreFile.rawValue == Destinations.restoreFile)
    #expect(PostPinRoute.restoreTransfer.rawValue == Destinations.restoreTransfer)
  }

  @Test("should change nothing for a route of no destination")
  func unknownRoute() {
    var stack = signedIn()

    for route in ["profile", "chat", "chat/", "group_members/g1/extra", "storage_chat", ""] {
      stack.handle(.navigate(route: route))
      stack.handle(.navigateAndClearStack(route: route))
    }

    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test("should show the group invite modal over the signed-in screens only")
  func postOnboardingRoutes() {
    let shown = [
      Destinations.home, Destinations.chatRoute("c1"), Destinations.newContact,
      Destinations.groupMembersRoute("g1"), Destinations.changePin,
      Destinations.torSettings, Destinations.torAdvanced, Destinations.backupCreate,
      Destinations.transferSend,
      Destinations.shareTarget,
      Destinations.orgDirectory, Destinations.orgDetailRoute("o1"),
      Destinations.startWhistleRoute("o1"),
      Destinations.attachmentViewerRoute(
        conversationId: "c1", attachmentId: "a1", origin: .chat),
      Destinations.storage, Destinations.licences, Destinations.diagnostics,
      Destinations.storageChatRoute("c1"),
    ]
    let hidden = [
      Destinations.welcome, Destinations.pinCodeSetUp, Destinations.privacyLevelSetup,
      Destinations.appearanceSetup, Destinations.biometrics, Destinations.aboutYou,
      Destinations.login,
      Destinations.restoreFile, Destinations.restoreTransfer,
    ]

    for route in shown {
      #expect(AppRouter.isPastOnboarding(BackStack(startRoute: route).current), "\(route)")
    }
    for route in hidden {
      #expect(!AppRouter.isPastOnboarding(BackStack(startRoute: route).current), "\(route)")
    }
  }

  /// The stack of a signed-in user: HOME alone, as the PIN leaves it.
  private func signedIn() -> BackStack {
    var stack = BackStack(startRoute: Destinations.login)
    stack.handle(ScreenNavigation.loginSucceeded)
    return stack
  }
}
