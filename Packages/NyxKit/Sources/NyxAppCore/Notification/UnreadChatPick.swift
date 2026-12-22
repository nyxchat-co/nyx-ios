import NyxDomain
import NyxFoundation
import NyxNetwork

/// Which chat the generic "New message" leads to, from the unread counts alone: nyx-android's
/// `UnreadChatPick`.
enum UnreadChatPick: Equatable {
  /// Nothing unread yet: the message may still be on its way.
  case none
  case one(String)
  /// Several chats are unread: the list is the right place.
  case several

  /// Only visible, live, unmuted direct chats and groups count: those are the ones that can notify.
  static func of(_ rows: [Conversation], now: Int64) -> UnreadChatPick {
    let unread = rows.filter {
      $0.unreadCount > 0 && !$0.isHidden && !$0.isMuted(at: now) && $0.status == .active
        && ($0.type == .direct || $0.type == .group)
    }
    switch unread.count {
    case 0: return .none
    case 1: return .one(unread[0].id)
    default: return .several
    }
  }
}

/// The chat the generic "New message" is about, which names none: the one visible chat with an
/// unread message, once it has arrived. Nil when several chats are unread, or none shows up in
/// time. nyx-android's `FindUnreadChatUseCase`.
struct FindUnreadChatUseCase: Sendable {
  let messages: any MessageRepository
  var wait: Duration = .seconds(10)
  var now: @Sendable () -> Int64 = { SystemClock().currentTimeMillis }

  func callAsFunction() async -> String? {
    let found = try? await withTimeoutOrNil(wait, clock: ContinuousClock()) { [messages, now] in
      for try await rows in messages.getConversations() {
        let pick = UnreadChatPick.of(rows, now: now())
        if pick != .none { return pick }
      }
      return UnreadChatPick.none
    }
    guard case .one(let id)? = found else { return nil }
    return id
  }
}
