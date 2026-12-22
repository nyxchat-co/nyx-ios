import Testing

@testable import NyxDomain

/// `DeleteReach`: nyx-android's `DeleteReach`, the answer behind the "also delete for ..." choice.
@Suite
struct DeleteReachTests {
  @Test(
    "should offer the choice only where a request can reach the other side",
    arguments: [
      (ConversationType.direct, ConversationStatus.active, true),
      (.direct, .pending, false),
      (.direct, .closed, false),
      (.group, .active, true),
      (.group, .pending, false),
      (.group, .closed, false),
      (.whistle, .pending, true),
      (.whistle, .active, true),
      (.whistle, .closed, false),
      (.noteToSelf, .active, false),
    ])
  func offered(type: ConversationType, status: ConversationStatus, offered: Bool) {
    let conversation = Conversation(
      id: "c1", name: nil, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: type, status: status, avatarUrl: nil)

    #expect(DeleteReach.isOffered(for: conversation) == offered)
  }
}
