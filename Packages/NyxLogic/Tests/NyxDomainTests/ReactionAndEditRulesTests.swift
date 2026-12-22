import NyxProtocol
import Testing

@testable import NyxDomain

/// `ReactionRules` and `EditRules`: nyx-android's `ReactionAndEditRulesTest`. What may be reacted
/// to and edited, and what a tap does.
struct ReactionAndEditRulesTests {
  private static func conversation(_ type: ConversationType, _ status: ConversationStatus = .active)
    -> Conversation
  {
    Conversation(
      id: "c", name: nil, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: type, status: status, avatarUrl: nil)
  }

  private static func message(
    type: MessageType = .text, status: MessageStatus = .sent, deletedAt: Int64? = nil,
    viewOnce: Bool = false
  ) -> Message {
    Message(
      id: "m", conversationId: "c", senderId: "s", content: "hi", timestamp: 1, status: status,
      type: type, deletedAt: deletedAt, viewOnce: viewOnce)
  }

  private static let chats: [(ConversationType, ConversationStatus, Bool)] = [
    (.direct, .active, true), (.group, .active, true), (.whistle, .active, false),
    (.noteToSelf, .active, false), (.direct, .closed, false), (.group, .pending, false),
  ]

  @Test(
    "takes a reaction and an edit in an active direct chat or group only",
    arguments: ReactionAndEditRulesTests.chats)
  func takesControlFrames(type: ConversationType, status: ConversationStatus, expected: Bool) {
    let chat = Self.conversation(type, status)

    #expect(ReactionRules.canReact(Self.message(), in: chat) == expected)
    #expect(EditRules.canEdit(Self.message(), in: chat, isOwn: true) == expected)
  }

  @Test("takes neither in a chat that is gone")
  func noChat() {
    #expect(!ReactionRules.canReact(Self.message(), in: nil))
    #expect(!EditRules.canEdit(Self.message(), in: nil, isOwn: true))
  }

  @Test(
    "takes no reaction on a deleted message, a line about the chat or one waiting to be sent",
    arguments: [
      ReactionAndEditRulesTests.message(type: .system),
      ReactionAndEditRulesTests.message(status: .scheduled),
      ReactionAndEditRulesTests.message(deletedAt: 5),
    ])
  func noReaction(target: Message) {
    #expect(!ReactionRules.canReact(target, in: Self.conversation(.direct)))
  }

  @Test("reacts to an attachment message and to a view-once one")
  func reactsToAnyMessage() {
    #expect(
      ReactionRules.canReact(
        ReactionAndEditRulesTests.message(type: .image), in: Self.conversation(.group)))
    #expect(
      ReactionRules.canReact(
        ReactionAndEditRulesTests.message(viewOnce: true), in: Self.conversation(.group)))
  }

  @Test(
    "edits only our own text, however old, and not an attachment, a view-once one, a deleted one, a scheduled one or a line",
    arguments: [
      (ReactionAndEditRulesTests.message(), true, true),
      (ReactionAndEditRulesTests.message(), false, false),
      (ReactionAndEditRulesTests.message(type: .image), true, false),
      (ReactionAndEditRulesTests.message(type: .system), true, false),
      (ReactionAndEditRulesTests.message(viewOnce: true), true, false),
      (ReactionAndEditRulesTests.message(deletedAt: 5), true, false),
      (ReactionAndEditRulesTests.message(status: .scheduled), true, false),
    ])
  func edits(target: Message, isOwn: Bool, expected: Bool) {
    #expect(EditRules.canEdit(target, in: Self.conversation(.direct), isOwn: isOwn) == expected)
  }

  @Test("holds one reaction per person: a different tap replaces, the same one removes")
  func oneReactionPerPerson() {
    #expect(ReactionRules.after(current: nil, tapped: "👍") == "👍")
    #expect(ReactionRules.after(current: "👍", tapped: "❤️") == "❤️")
    #expect(ReactionRules.after(current: "👍", tapped: "👍") == nil)
  }

  @Test("sets, replaces and removes the heart of a double tap")
  func doubleTapHeart() {
    let heart = ReactionRules.quickReaction
    #expect(heart == "❤️")
    #expect(ReactionRules.after(current: nil, tapped: heart) == heart)
    #expect(ReactionRules.after(current: "👍", tapped: heart) == heart)
    #expect(ReactionRules.after(current: heart, tapped: heart) == nil)
  }

  @Test("offers six emoji, every one valid on the wire")
  func quickEmoji() {
    #expect(ReactionRules.quickEmoji.count == 6)
    #expect(ReactionRules.quickEmoji.allSatisfy(EmojiRules.isValid))
  }
}
