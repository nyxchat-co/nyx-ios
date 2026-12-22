import NyxFoundation

@testable import NyxDomain

/// The conversations the chat-list tests filter and search, as nyx-android's
/// `FilterConversationsUseCaseTest` and `SearchConversationsUseCaseTest` build them.
enum ChatFixtures {
  static func participant(_ id: String, _ name: String, _ isCurrentUser: Bool) -> Participant {
    Participant(
      userId: id, displayName: name, avatarUrl: nil, role: isCurrentUser ? .owner : .member,
      joinedAt: SystemClock().currentTimeMillis - 86_400_000, isCurrentUser: isCurrentUser)
  }

  static func message(_ conversationId: String, _ content: String, _ timestamp: Int64) -> Message {
    Message(
      id: "msg_\(conversationId)", conversationId: conversationId, senderId: "current",
      content: content, timestamp: timestamp, status: .delivered, type: .text)
  }

  static func conversation(
    _ id: String,
    name: String?,
    participants: [Participant],
    lastMessage: Message?,
    unreadCount: Int = 0,
    isPinned: Bool,
    isMuted: Bool = false,
    createdAt: Int64,
    updatedAt: Int64,
    type: ConversationType,
    orgId: String? = nil
  ) -> Conversation {
    Conversation(
      id: id, name: name, participants: participants, lastMessage: lastMessage,
      unreadCount: unreadCount, isPinned: isPinned, mutedUntil: isMuted ? .max : nil,
      createdAt: createdAt, updatedAt: updatedAt, type: type, status: .active, avatarUrl: nil,
      orgId: orgId)
  }

  /// Alice (direct, pinned, most recent), Team Chat (group, pinned, older), John (direct) and
  /// Project Alpha (group, muted).
  static func filterConversations() -> [Conversation] {
    let now = SystemClock().currentTimeMillis
    return [
      conversation(
        "1", name: nil,
        participants: [
          participant("current", "Current User", true),
          participant("alice", "Alice Johnson", false),
        ],
        lastMessage: message("1", "Hello there!", now - 1_000), unreadCount: 2, isPinned: true,
        createdAt: now - 86_400_000, updatedAt: now - 1_000, type: .direct),
      conversation(
        "2", name: "Team Chat",
        participants: [
          participant("current", "Current User", true), participant("bob", "Bob Smith", false),
          participant("charlie", "Charlie Brown", false),
        ],
        lastMessage: message("2", "Meeting at 3pm", now - 3_600_000), isPinned: true,
        createdAt: now - 172_800_000, updatedAt: now - 3_600_000, type: .group),
      conversation(
        "3", name: nil,
        participants: [
          participant("current", "Current User", true), participant("john", "John Doe", false),
        ],
        lastMessage: message("3", "See you tomorrow", now - 7_200_000), isPinned: false,
        createdAt: now - 259_200_000, updatedAt: now - 7_200_000, type: .direct),
      conversation(
        "4", name: "Project Alpha",
        participants: [
          participant("current", "Current User", true), participant("david", "David Wilson", false),
          participant("eve", "Eve Adams", false),
        ],
        lastMessage: message("4", "Great work everyone!", now - 10_800_000), unreadCount: 1,
        isPinned: false, isMuted: true, createdAt: now - 345_600_000, updatedAt: now - 10_800_000,
        type: .group),
    ]
  }

  /// Alice (direct, pinned) and Team Chat (group).
  static func searchConversations() -> [Conversation] {
    let now = SystemClock().currentTimeMillis
    return [
      conversation(
        "1", name: nil,
        participants: [
          participant("current", "Current User", true),
          participant("alice", "Alice Johnson", false),
        ],
        lastMessage: message("1", "Hello there!", now - 1_000), unreadCount: 2, isPinned: true,
        createdAt: now - 86_400_000, updatedAt: now - 1_000, type: .direct),
      conversation(
        "2", name: "Team Chat",
        participants: [
          participant("current", "Current User", true), participant("bob", "Bob Smith", false),
          participant("charlie", "Charlie Brown", false),
        ],
        lastMessage: message("2", "Meeting at 3pm", now - 3_600_000), isPinned: false,
        createdAt: now - 172_800_000, updatedAt: now - 3_600_000, type: .group),
    ]
  }

  static func whistle(id: String = "whistle_1", name: String = "Demo News") -> Conversation {
    conversation(
      id, name: name,
      participants: [participant("whistle_did", "", true), participant("thread_did", name, false)],
      lastMessage: nil, isPinned: false, createdAt: 1_000, updatedAt: 1_000, type: .whistle,
      orgId: "org_demo_news")
  }
}
