import NyxDomain
import NyxPushCore
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// nyx-android's `ProcessDeathRestoreTest`: a process death never reopens a screen behind the PIN,
/// and the screens of a running process stay as they were when its scene is drawn again.
///
/// Android restores an activity's saved state, back stack included, in the new process, which
/// `ProcessInstanceState` keeps out. Nothing of the stack is saved on iOS: the router lives as
/// long as the process, in the shell, and a new process starts on the start destination
/// (`MainActivityRestoreWiringTests` pins that the app opts into no restoration). So a process
/// here is what one holds, `SimulatedProcess`, and a process death replaces it whole. Its screens
/// are drawn as `DestinationView` draws them, the top entry's view model made through the
/// router's store, and a conversation's starts loading as it is made, as `ChatViewModel` does.
///
/// The case of a starting intent that is not cleaned has no counterpart: the app takes no URL,
/// so there is no deep link to follow (parity.md, Composition root).
@MainActor
struct ProcessDeathRestoreTests {
  static let conversationId = "conversation-1"

  @Test("should open on the PIN and load no conversation when a new process recreates the activity")
  func newProcessOpensOnThePin() async {
    // Given - unlocked and reading a conversation
    let first = SimulatedProcess()
    await unlockAndOpenConversation(first)

    // When - the system kills the backgrounded app and the user returns from the app switcher
    let restored = SimulatedProcess()
    await restored.launch()

    // Then - the new process shows the login screen and nothing behind it
    #expect(restored.currentRoute == Destinations.login)
    #expect(restored.router.stack?.screenRoutes == [Destinations.login])
    #expect(restored.shownRoutes == [Destinations.login])
    #expect(restored.loadedConversations.isEmpty)
  }

  @Test(
    "should keep the conversation and ask for no PIN when the activity is recreated in the same process"
  )
  func sameProcessKeepsTheConversation() async {
    // Given - unlocked and reading a conversation
    let process = SimulatedProcess()
    await unlockAndOpenConversation(process)
    process.shownRoutes.removeAll()

    // When - the scene is drawn again, as after a rotation
    process.draw()

    // Then - the same conversation, its view model kept rather than loading again, and no login
    #expect(process.currentRoute == Destinations.chatRouteWithMessagePattern)
    #expect(process.shownRoutes == [Destinations.chatRouteWithMessagePattern])
    #expect(process.loadedConversations == [Self.conversationId])
  }

  @Test(
    "should keep the conversation across a rotation in a process that started from an earlier one's state"
  )
  func laterProcessKeepsItsOwnConversation() async {
    // Given - a new process opened on the login screen after a process death, and the PIN passed
    let first = SimulatedProcess()
    await unlockAndOpenConversation(first)
    let restored = SimulatedProcess()
    await unlockAndOpenConversation(restored)
    restored.shownRoutes.removeAll()

    // When - the scene is drawn again
    restored.draw()

    // Then - what the new process holds is its own, so it stays
    #expect(restored.currentRoute == Destinations.chatRouteWithMessagePattern)
    #expect(restored.shownRoutes == [Destinations.chatRouteWithMessagePattern])
    #expect(restored.loadedConversations == [Self.conversationId])
  }

  @Test(
    "should open on the PIN and load no conversation when a notification tap starts the process")
  func startingTapOpensOnThePin() async {
    // Given - a new process the tap on a chat notification starts: the closest the app has to a
    // starting intent that names a screen
    let process = SimulatedProcess()
    #expect(process.routeHandler.handleStartingNotification(localTap(.chat)))

    // When
    await process.launch()

    // Then - the login screen, as for a plain launch, and nothing behind it; the tab waits for
    // the main screen past the PIN
    #expect(process.currentRoute == Destinations.login)
    #expect(process.shownRoutes == [Destinations.login])
    #expect(process.loadedConversations.isEmpty)
    #expect(process.routeHandler.tabRequest == .chats)
  }

  /// The PIN, then a conversation from the chat list, as the login screen and the chat list
  /// navigate.
  private func unlockAndOpenConversation(_ process: SimulatedProcess) async {
    await process.launch()
    #expect(process.currentRoute == Destinations.login, "the app opens on the PIN")
    await process.send { $0.navigateAndClearStack(Destinations.home) }
    await process.send { $0.navigate(Destinations.chatRoute(Self.conversationId)) }
    #expect(process.currentRoute == Destinations.chatRouteWithMessagePattern)
    #expect(process.loadedConversations.last == Self.conversationId)
  }
}

/// What one process of the app holds in memory: the navigation handler, the router and its store,
/// and the notification route handler. A process death replaces it whole.
@MainActor
final class SimulatedProcess {
  let navigationHandler = NavigationHandlerImpl()
  let router: AppRouter
  let routeHandler: NotificationRouteHandler
  /// The routes whose screens were drawn, in order.
  var shownRoutes: [String] = []
  /// The conversations a chat screen's view model started loading, in order.
  var loadedConversations: [String] = []
  private var sent = 0

  init() {
    router = AppRouter(navigationEvents: navigationHandler.navigationEvents)
    routeHandler = NotificationRouteHandler(navigationHandler: navigationHandler)
  }

  var currentRoute: String? { router.stack?.current?.destination.pattern }

  /// The scene connects: the router starts and the stack opens on the start destination of a
  /// set-up install, as the shell opens it once `NavigationViewModel` answers.
  func launch() async {
    router.start()
    router.setStartDestination(Destinations.login)
    draw()
  }

  /// A screen's navigation call, carried out and drawn.
  func send(_ call: (NavigationHandlerImpl) -> Void) async {
    call(navigationHandler)
    sent += 1
    let router = router
    let sent = sent
    #expect(await waitUntil { router.eventsApplied == sent })
    draw()
  }

  /// Draws the top screen, making its view model through the router's store the first time.
  func draw() {
    guard let entry = router.stack?.current else { return }
    shownRoutes.append(entry.destination.pattern)
    if case .chat(let conversationId, _) = entry.destination {
      _ = router.screens.object(ConversationProbe.self, for: entry.id) {
        loadedConversations.append(conversationId)
        return ConversationProbe()
      }
    }
  }
}

/// A chat screen's view model, which loads its conversation as it is made.
final class ConversationProbe {}
