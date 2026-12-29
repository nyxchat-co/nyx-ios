import Foundation
import NyxDomain
import NyxPush
import NyxPushCore
import NyxTestSupport
import Testing
import os

@testable import NyxAppCore

/// The `userInfo` of a tap on one of the app's notifications of `kind`, as
/// `SystemUserNotificationCenter` posts it.
func localTap(_ kind: NotificationKind) -> [AnyHashable: Any] {
  [SystemUserNotificationCenter.kindKey: kind.rawValue]
}

/// The `userInfo` of a tap on a wake alert that shows `kinds`, as `WakeContent` writes it.
func wakeTap(_ kinds: [NotificationKind]) -> [AnyHashable: Any] {
  [WakeContent.kindsKey: kinds.map(\.rawValue)]
}

/// nyx-android's `NotificationIntentsTest`: the route a tapped notification names. The cases of
/// the token, the `PendingIntent` and the intent's flags have no counterpart (parity.md, Push).
struct NotificationIntentsTests {
  @Test("should route a tap on its own notification to the chat list")
  func chatToChatList() {
    #expect(NotificationRoute.of(localTap(.connection)) == .chatList)
    #expect(NotificationRoute.of(wakeTap([.connection])) == .chatList)
  }

  @Test("should route a tap on the generic New message to the one that finds its chat")
  func messageToNewMessage() {
    for kind in [NotificationKind.chat, .message] {
      #expect(NotificationRoute.of(localTap(kind)) == .newMessage, "\(kind)")
    }
    #expect(NotificationRoute.of(wakeTap([.message])) == .newMessage)
    #expect(NotificationRoute.of(wakeTap([.chat, .whistle])) == .newMessage)
    #expect(NotificationRoute.newMessage.tab == .chats)
  }

  @Test("should route a tap on its own whistle notification to the Whistles tab")
  func whistleToWhistles() {
    #expect(NotificationRoute.of(localTap(.whistle)) == .whistles)
    #expect(NotificationRoute.of(wakeTap([.whistle])) == .whistles)
  }

  @Test("should route a tap on a missed or an ended call to the Calls tab")
  func callsToCalls() {
    let missed = AppCallEnvironment.missedCall(titled: "Missed call")
    #expect(NotificationRoute.of(missed.content.userInfo) == .calls)
    #expect(missed.identifier == SystemIncomingNotifier.identifier(for: .missedCall))
    #expect(NotificationRoute.of(wakeTap([.missedCall])) == .calls)
    #expect(NotificationRoute.of(wakeTap([.missedCall, .callEnded])) == .calls)
    #expect(NotificationRoute.of(wakeTap([.chat, .missedCall])) == .newMessage)
    #expect(NotificationRoute.of(wakeTap([.connection, .missedCall])) == .chatList)
    #expect(NotificationRoute.calls.tab == .calls)
  }

  @Test("should route a tap on a missed group call to the chat list, which alone can lead to it")
  func missedGroupCall() {
    #expect(NotificationRoute.of(localTap(.missedGroupCall)) == .chatList)
  }

  @Test("should treat forged routing extras as a plain launch")
  func forgedKind() {
    #expect(NotificationRoute.of([SystemUserNotificationCenter.kindKey: "whistles"]) == nil)
    #expect(NotificationRoute.of([WakeContent.kindsKey: ["WHISTLE", "guessed"]]) == nil)
  }

  @Test("should treat a token of the wrong type as a plain launch")
  func wrongType() {
    #expect(NotificationRoute.of([SystemUserNotificationCenter.kindKey: 7]) == nil)
    #expect(NotificationRoute.of([WakeContent.kindsKey: "WHISTLE"]) == nil)
  }

  @Test("should treat the right token with an unknown route as a plain launch")
  func unknownRoute() {
    #expect(NotificationRoute.of([SystemUserNotificationCenter.kindKey: "CALL"]) == nil)
    #expect(NotificationRoute.of(wakeTap([])) == nil)
  }

  @Test("should treat a plain launch as no route")
  func plainLaunch() {
    #expect(NotificationRoute.of([:]) == nil)
    #expect(NotificationRoute.of(["aps": ["alert": "x"]]) == nil)
  }

  @Test("should treat a forged backup route on the exported launcher as a plain launch")
  func forgedBackupRoute() {
    // Another app asks for Create backup in the words Android's launcher is asked in: the reminder
    // has no route of the kind's, it is told apart by its category (`AppShell`)
    #expect(NotificationRoute.of(["route": "backup"]) == nil)
    #expect(NotificationRoute.of([SystemUserNotificationCenter.kindKey: "backup"]) == nil)
    #expect(NotificationRoute.of([WakeContent.kindsKey: ["backup"]]) == nil)
    #expect(
      NotificationRoute.of(["category": BackupReminderNotifierImpl.categoryIdentifier]) == nil)
  }
}

/// nyx-android's `NotificationRouteHandlerTest`.
@MainActor
struct NotificationRouteHandlerTests {
  let navigation = RecordingNavigationHandler()
  let handler: NotificationRouteHandler

  init() {
    handler = NotificationRouteHandler(navigationHandler: navigation)
  }

  @Test("should bring the chat list forward for a tap on a chat notification")
  func chatTap() {
    let handled = handler.handle(localTap(.chat))

    #expect(handled)
    #expect(navigation.events == [.popUpTo(route: Destinations.home, inclusive: false)])
    #expect(handler.takeTabRequest() == .chats)
  }

  @Test("should park the chat a wake alert names, once, and none for a tap that names none")
  func chatNamed() {
    var tap = wakeTap([.chat])
    tap[WakeContent.chatKey] = "chat-1"

    handler.handle(tap)
    #expect(handler.takeChatRequest() == "chat-1")
    #expect(handler.takeChatRequest() == nil)

    handler.handle(wakeTap([.chat]))
    #expect(handler.takeChatRequest() == nil)
  }

  @Test("should forget a chat request nobody took within the hour")
  func chatRequestExpires() {
    let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_000_000))
    let timed = NotificationRouteHandler(
      navigationHandler: navigation, now: { clock.withLock { $0 } })
    var tap = wakeTap([.chat])
    tap[WakeContent.chatKey] = "chat-1"

    timed.handle(tap)
    clock.withLock { $0 = $0.addingTimeInterval(3601) }
    #expect(timed.takeChatRequest() == nil)

    timed.handle(tap)
    clock.withLock { $0 = $0.addingTimeInterval(3599) }
    #expect(timed.takeChatRequest() == "chat-1")
  }

  @Test("should ask for the unread chat on a New message that names none, once")
  func unreadRequest() {
    handler.handle(localTap(.chat))
    #expect(handler.takeUnreadRequest())
    #expect(!handler.takeUnreadRequest())

    var named = wakeTap([.chat])
    named[WakeContent.chatKey] = "chat-1"
    handler.handle(named)
    #expect(!handler.takeUnreadRequest())

    handler.handleStartingNotification(wakeTap([.message]))
    #expect(handler.takeUnreadRequest())

    handler.handle(localTap(.whistle))
    handler.handle(localTap(.connection))
    #expect(!handler.takeUnreadRequest())
  }

  @Test("should forget an unread request nobody took within the hour")
  func unreadRequestExpires() {
    let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_000_000))
    let timed = NotificationRouteHandler(
      navigationHandler: navigation, now: { clock.withLock { $0 } })
    timed.handle(localTap(.chat))
    clock.withLock { $0 = $0.addingTimeInterval(3601) }
    #expect(!timed.takeUnreadRequest())
  }

  @Test("should bring the Whistles tab forward for a tap on a whistle notification")
  func whistleTap() {
    let handled = handler.handle(localTap(.whistle))

    #expect(handled)
    #expect(navigation.events == [.popUpTo(route: Destinations.home, inclusive: false)])
    #expect(handler.takeTabRequest() == .whistles)
  }

  @Test("should ask for the tab of the latest tap only")
  func latestTapOnly() {
    // A chat tap and then a whistle tap, both before the main screen takes one, as while locked.
    handler.handle(localTap(.chat))
    handler.handle(localTap(.whistle))

    #expect(handler.takeTabRequest() == .whistles)
    #expect(handler.takeTabRequest() == nil)
  }

  @Test("should ask for the tab of the tap that created the activity without popping")
  func startingTap() {
    // The tap that launched the app: no back stack to pop yet; the tab waits past the PIN.
    let handled = handler.handleStartingNotification(localTap(.whistle))

    #expect(handled)
    #expect(navigation.events.isEmpty)
    #expect(handler.takeTabRequest() == .whistles)
  }

  @Test("should never navigate to the signed-in screens itself")
  func neverNavigates() {
    for kind in NotificationKind.allCases {
      handler.handle(localTap(kind))
    }

    #expect(navigation.navigatedRoutes.isEmpty)
    #expect(
      !navigation.events.contains {
        if case .navigateAndClearStack = $0 { true } else { false }
      })
  }

  @Test("should leave navigation alone for forged routing extras")
  func forged() {
    let forged: [AnyHashable: Any] = [SystemUserNotificationCenter.kindKey: "whistles"]

    let handled = handler.handle(forged)
    let handledAtStart = handler.handleStartingNotification(forged)

    #expect(!handled)
    #expect(!handledAtStart)
    #expect(navigation.events.isEmpty)
    #expect(handler.takeTabRequest() == nil)
  }

  @Test("should leave navigation alone for a plain launch")
  func plainLaunch() {
    let handled = handler.handle([:])
    let handledAtStart = handler.handleStartingNotification([:])

    #expect(!handled)
    #expect(!handledAtStart)
    #expect(navigation.events.isEmpty)
  }
}

/// nyx-android's `NotificationTapNavigationTest`: a tap and the lock against the real router.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NotificationTapNavigationTests {
  let navigationHandler = NavigationHandlerImpl()
  let routeHandler: NotificationRouteHandler
  let router: AppRouter
  /// The requests sent so far, which the router has carried out once its count reaches it.
  let sent = SentCount()

  init() {
    routeHandler = NotificationRouteHandler(navigationHandler: navigationHandler)
    router = AppRouter(navigationEvents: navigationHandler.navigationEvents)
    router.setStartDestination(Destinations.login)
    router.start()
  }

  @Test("should keep the login screen when a tap follows the lock")
  func tapAfterLock() async {
    // Signed in, on a conversation, with a notification posted while in the background.
    await signInAndOpenConversation()

    // The return to the foreground locks, and the tap is handed over after that.
    lock()
    tap(localTap(.chat))

    await assertLocked()
  }

  @Test("should keep the login screen when the lock follows a tap")
  func lockAfterTap() async {
    await signInAndOpenConversation()

    tap(localTap(.chat))
    lock()

    await assertLocked()
  }

  @Test("should keep the login screen for a tap on a notification left from before the lock")
  func oldNotificationAfterLock() async {
    // Locked earlier, and the app left on the login screen.
    await signInAndOpenConversation()
    lock()
    await applied()

    // The old notification is tapped later, with no new lock.
    tap(localTap(.chat))

    await assertLocked()
  }

  @Test("should bring the chat list forward for a tap while the app is unlocked")
  func tapWhileUnlocked() async {
    await signInAndOpenConversation()

    tap(localTap(.chat))

    await applied()
    #expect(router.stack?.screenRoutes == [Destinations.home])
    #expect(routeHandler.takeTabRequest() == .chats)
  }

  @Test("should bring the Whistles tab forward for a whistle tap while the app is unlocked")
  func whistleTapWhileUnlocked() async {
    await signInAndOpenConversation()

    tap(localTap(.whistle))

    await applied()
    #expect(router.stack?.screenRoutes == [Destinations.home])
    #expect(routeHandler.takeTabRequest() == .whistles)
  }

  @Test("should keep the login screen when a whistle tap follows the lock")
  func whistleTapAfterLock() async {
    await signInAndOpenConversation()

    lock()
    tap(localTap(.whistle))

    await assertLocked()
  }

  private func signInAndOpenConversation() async {
    send { $0.navigateAndClearStack(Destinations.home) }
    send { $0.navigate(Destinations.chatRoute("c1")) }
    await applied()
    #expect(
      router.stack?.screenRoutes == [Destinations.home, Destinations.chatRouteWithMessagePattern])
  }

  /// What `AppLockObserver`'s lock navigates.
  private func lock() {
    send { $0.navigateAndClearStack(Destinations.login) }
  }

  private func tap(_ userInfo: [AnyHashable: Any]) {
    if routeHandler.handle(userInfo) { sent.count += 1 }
  }

  private func send(_ call: (NavigationHandlerImpl) -> Void) {
    call(navigationHandler)
    sent.count += 1
  }

  /// Waits until the router has carried out every request sent.
  private func applied() async {
    #expect(await waitUntil { router.eventsApplied == sent.count })
  }

  private func assertLocked() async {
    await applied()
    #expect(router.stack?.current?.route == Destinations.login)
    #expect(router.stack?.screenRoutes == [Destinations.login])
  }

  @MainActor
  final class SentCount {
    var count = 0
  }
}
