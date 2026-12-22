import Testing

@testable import NyxDomain

/// `ForwardRules`: what may be forwarded, and where.
struct ForwardRulesTests {
  private static func message(
    _ type: MessageType = .text, content: String = "hi", status: MessageStatus = .sent,
    deleted: Bool = false, viewOnce: Bool = false
  ) -> Message {
    Message(
      id: "m", conversationId: "c", senderId: "s", content: content, timestamp: 1, status: status,
      type: type, deletedAt: deleted ? 5 : nil, viewOnce: viewOnce)
  }

  private static func conversation(_ type: ConversationType, _ status: ConversationStatus = .active)
    -> Conversation
  {
    Conversation(
      id: "c", name: nil, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: type, status: status, avatarUrl: nil)
  }

  @Test(
    "which messages forward",
    arguments: [
      (message(), true),
      (message(.image, content: ""), true),
      (message(.file, content: "caption"), true),
      (message(content: " \n"), false),
      (message(deleted: true), false),
      (message(viewOnce: true), false),
      (message(status: .scheduled), false),
      (message(.system), false),
    ])
  func messages(_ message: Message, _ forwards: Bool) {
    #expect(ForwardRules.canForward(message) == forwards)
  }

  @Test(
    "which chats forward and which take a forward",
    arguments: [
      (conversation(.direct), true, true), (conversation(.group), true, true),
      (conversation(.noteToSelf), true, true), (conversation(.whistle), false, false),
      (conversation(.direct, .closed), true, false),
    ])
  func chats(_ chat: Conversation, _ forwardsFrom: Bool, _ accepts: Bool) {
    #expect(ForwardRules.canForwardFrom(chat) == forwardsFrom)
    #expect(ForwardRules.acceptsForward(chat) == accepts)
  }
}
