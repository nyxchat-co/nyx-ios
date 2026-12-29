import Foundation
import NyxDomain
import NyxPush
import NyxPushCore
import Observation

/// Where a tap on a notification leads.
public enum NotificationRoute: String, Sendable, Hashable, CaseIterable {
  /// The chat list: a chat, connection or wake notification.
  case chatList = "chat_list"
  /// The Whistles tab: a whistle notification.
  case whistles
  /// The Calls tab: a missed call, or a call that ended.
  case calls
  /// The generic "New message", which names no chat: the chat list, and past the PIN the chat that
  /// holds the one unread message.
  case newMessage = "new_message"

  /// The tab the route brings forward.
  var tab: BottomNavItem {
    switch self {
    case .chatList, .newMessage: .chats
    case .whistles: .whistles
    case .calls: .calls
    }
  }

  /// The route of a tapped notification's `userInfo`, or nil for a plain launch: nyx-android's
  /// `NotificationIntents.routeOf`.
  ///
  /// The app's own notifications name their kind under `SystemUserNotificationCenter.kindKey`,
  /// and the wake alerts the notification service extension delivers name theirs under
  /// `WakeContent.kindsKey`. A whistle goes to the Whistles tab and a call to the Calls tab, and a
  /// wake alert there only when it shows nothing but whistles or calls; every other kind goes to the
  /// chat list, a missed group call among them. A `userInfo` that names no kind this app posts, or
  /// names one in a value of the wrong type, is a plain launch.
  ///
  /// Android also checks a token minted in the process that posted the notification, as another
  /// app can start `MainActivity` with routing extras, and a notification an earlier process
  /// posted carries a token no longer valid. The system hands this app's delegate the taps on its
  /// own notifications only, and a wake alert comes from the extension, which cannot hold a token
  /// of the app's process; so the kind alone routes (see parity.md, Platform differences,
  /// Notification taps).
  static func of(_ userInfo: [AnyHashable: Any]) -> NotificationRoute? {
    if let name = userInfo[SystemUserNotificationCenter.kindKey] {
      guard let name = name as? String, let kind = Self.kind(named: name) else { return nil }
      return route(of: [kind])
    }
    if let names = userInfo[WakeContent.kindsKey] {
      guard let names = names as? [String] else { return nil }
      let kinds = names.compactMap(Self.kind(named:))
      guard !kinds.isEmpty, kinds.count == names.count else { return nil }
      return route(of: kinds)
    }
    return nil
  }

  private static func route(of kinds: [NotificationKind]) -> NotificationRoute {
    if kinds.allSatisfy({ $0 == .whistle }) { return .whistles }
    if kinds.allSatisfy({ $0 == .missedCall || $0 == .callEnded }) { return .calls }
    return kinds.contains { $0 == .chat || $0 == .message } ? .newMessage : .chatList
  }

  private static func kind(named name: String) -> NotificationKind? {
    NotificationKind.allCases.first { Array($0.rawValue.utf8) == Array(name.utf8) }
  }
}

/// Carries out a tap on a notification.
///
/// The tap pops the stack down to HOME, never past the login screen (the router's gate rule), and
/// asks the main screen for the tab of its route. It never navigates to a signed-in screen
/// itself: with the app locked, the PIN comes first, and the tab waits for the main screen.
@MainActor
@Observable
public final class NotificationRouteHandler {
  /// The tab the latest tap asked for, until the main screen takes it: a conflated channel, so a
  /// later tap replaces an earlier one nobody took.
  public private(set) var tabRequest: BottomNavItem?

  /// The note the latest tap on a reminder asked for, until the main screen takes it.
  public private(set) var reminderRequest: ReminderTarget?

  /// The chat a tap on a wake alert of the phone's one chat asked for, until the main screen takes
  /// it.
  public private(set) var chatRequest: String?

  /// When a tap on the generic "New message" asked for its chat, until the main screen takes it.
  @ObservationIgnored private var unreadRequestedAt: Date?

  /// Whether a tap on the generic "New message" waits for the chat of its message.
  public private(set) var unreadRequest = false

  /// When `chatRequest` was made, so a tap nobody took within `requestLifetime` is forgotten.
  @ObservationIgnored private var chatRequestedAt: Date?

  /// How long a chat request waits for the main screen: an hour, as nyx-android's
  /// `PendingChatRequestStore` does.
  static let requestLifetime: TimeInterval = 3600

  /// The chat of a note with a reminder, and the note.
  public struct ReminderTarget: Hashable, Sendable {
    public let conversationId: String
    public let messageId: String
  }

  @ObservationIgnored private let navigationHandler: any NavigationHandler
  @ObservationIgnored private let now: @Sendable () -> Date

  public init(
    navigationHandler: any NavigationHandler, now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.navigationHandler = navigationHandler
    self.now = now
  }

  /// A tap while the app's screens are up: back to HOME, then the tab.
  ///
  /// - Returns: whether the notification had a route.
  @discardableResult
  public func handle(_ userInfo: [AnyHashable: Any]) -> Bool {
    guard let route = NotificationRoute.of(userInfo) else { return false }
    navigationHandler.popUpTo(Destinations.home, inclusive: false)
    tabRequest = route.tab
    requestChat(Self.chat(of: userInfo))
    requestUnread(route)
    return true
  }

  /// The tap that launched the app, before there is a back stack to pop: the tab only, which waits
  /// for the main screen past the PIN.
  ///
  /// - Returns: whether the notification had a route.
  @discardableResult
  public func handleStartingNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
    guard let route = NotificationRoute.of(userInfo) else { return false }
    tabRequest = route.tab
    requestChat(Self.chat(of: userInfo))
    requestUnread(route)
    return true
  }

  /// A "New message" that names a chat is opened by `requestChat`; one that names none asks the
  /// main screen to find it.
  private func requestUnread(_ route: NotificationRoute) {
    let asked = route == .newMessage && chatRequest == nil
    unreadRequestedAt = asked ? now() : nil
    unreadRequest = asked
  }

  private func requestChat(_ chat: String?) {
    chatRequest = chat
    chatRequestedAt = chat == nil ? nil : now()
  }

  /// Asks the main screen for a chat, with the chat list under it.
  func openChat(_ chat: String) {
    tabRequest = .chats
    requestChat(chat)
  }

  /// The internal id of the chat a wake alert names, or nil: a list route, or any other value.
  private static func chat(of userInfo: [AnyHashable: Any]) -> String? {
    guard let chat = userInfo[WakeContent.chatKey] as? String, !chat.isEmpty else { return nil }
    return chat
  }

  /// A tap on the notification of a reminder: the note's chat, after the PIN, with the screens
  /// the running app shows popped down to HOME first. A `userInfo` that names no note is a plain
  /// launch.
  ///
  /// - Returns: whether the notification had a route.
  @discardableResult
  public func handleReminder(_ userInfo: [AnyHashable: Any], appIsRunning: Bool) -> Bool {
    guard let conversationId = userInfo[NoteReminderSchedulerImpl.conversationKey] as? String,
      let messageId = userInfo[NoteReminderSchedulerImpl.messageKey] as? String
    else { return false }
    if appIsRunning { navigationHandler.popUpTo(Destinations.home, inclusive: false) }
    reminderRequest = ReminderTarget(conversationId: conversationId, messageId: messageId)
    return true
  }

  /// Takes the note asked for, if any, so it is opened once.
  public func takeReminderRequest() -> ReminderTarget? {
    defer { reminderRequest = nil }
    return reminderRequest
  }

  /// Takes the chat asked for, if any, so it is opened once.
  public func takeChatRequest() -> String? {
    defer {
      chatRequest = nil
      chatRequestedAt = nil
    }
    guard let requested = chatRequestedAt,
      now().timeIntervalSince(requested) <= Self.requestLifetime
    else { return nil }
    return chatRequest
  }

  /// Whether a fresh tap on the generic "New message" waited for its chat, once; empties it.
  public func takeUnreadRequest() -> Bool {
    defer {
      unreadRequest = false
      unreadRequestedAt = nil
    }
    guard let requested = unreadRequestedAt else { return false }
    return now().timeIntervalSince(requested) <= Self.requestLifetime
  }

  /// Takes the tab asked for, if any, so it is applied once.
  public func takeTabRequest() -> BottomNavItem? {
    defer { tabRequest = nil }
    return tabRequest
  }
}
