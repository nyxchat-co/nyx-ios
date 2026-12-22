import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `DoubleTapRules` and `DoubleTapStore`: nyx-android's `DoubleTapRulesTest` and
/// `DoubleTapStoreTest`. What a double tap does for each choice, and how the choice is kept.
@Suite
struct DoubleTapTests {
  private let preferences = InMemoryAutoDownloadPreferences()

  private static let chat = Conversation(
    id: "c", name: nil, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
    createdAt: 0, updatedAt: 0, type: .direct, status: .active, avatarUrl: nil)

  private static func message(
    type: MessageType = .text, status: MessageStatus = .sent, deletedAt: Int64? = nil
  ) -> Message {
    Message(
      id: "m", conversationId: "c", senderId: "s", content: "hi", timestamp: 1, status: status,
      type: type, deletedAt: deletedAt)
  }

  private static func resolve(
    _ choice: DoubleTapChoice, message: Message = message(), in conversation: Conversation? = chat,
    canReply: Bool = true, isOwn: Bool = false
  ) -> DoubleTapOutcome? {
    DoubleTapRules.resolve(
      choice, message: message, in: conversation, canReply: canReply, isOwn: isOwn)
  }

  @Test("a double tap reacts with the heart by default")
  func reactsWithTheHeartByDefault() {
    #expect(DoubleTapChoice.default == DoubleTapChoice(kind: .react, emoji: "❤️"))
    #expect(Self.resolve(.default) == .react("❤️"))
  }

  @Test("it reacts with the chosen emoji, but not where a reaction is refused")
  func reactsWithTheChosenEmoji() {
    let thumbs = DoubleTapChoice(kind: .react, emoji: "👍")

    #expect(Self.resolve(thumbs) == .react("👍"))
    #expect(Self.resolve(thumbs, message: Self.message(type: .system)) == nil)
    #expect(Self.resolve(thumbs, message: Self.message(deletedAt: 5)) == nil)
  }

  @Test("it replies only where the composer takes input and the message is a real one")
  func repliesWhereAllowed() {
    let reply = DoubleTapChoice(kind: .reply)

    #expect(Self.resolve(reply) == .reply)
    #expect(Self.resolve(reply, canReply: false) == nil)
    #expect(Self.resolve(reply, message: Self.message(type: .system)) == nil)
    #expect(Self.resolve(reply, message: Self.message(status: .scheduled)) == nil)
  }

  @Test("it edits only our own message that may be edited")
  func editsOnlyOwnEditableMessages() {
    let edit = DoubleTapChoice(kind: .edit)

    #expect(Self.resolve(edit, isOwn: true) == .edit)
    #expect(Self.resolve(edit, isOwn: false) == nil)
    #expect(Self.resolve(edit, canReply: false, isOwn: true) == nil)
    #expect(Self.resolve(edit, message: Self.message(type: .image), isOwn: true) == nil)
  }

  @Test("off does nothing")
  func offDoesNothing() {
    #expect(Self.resolve(DoubleTapChoice(kind: .off), isOwn: true) == nil)
  }

  @Test("the store reads React with the heart before a choice, and for values that are not ours")
  func readsTheDefault() {
    #expect(DoubleTapStore(preferences: preferences).choice == .default)

    preferences.values = [DoubleTapStore.kindKey: "SHAKE", DoubleTapStore.emojiKey: "🦆"]

    #expect(DoubleTapStore(preferences: preferences).choice == .default)
  }

  @Test("a saved choice is the value at once, stored by name, and after the store is made again")
  func aSavedChoiceIsKept() throws {
    let store = DoubleTapStore(preferences: preferences)
    let choice = DoubleTapChoice(kind: .react, emoji: "🙏")

    try store.set(choice)

    #expect(store.choice == choice)
    #expect(preferences.values[DoubleTapStore.kindKey] == "REACT")
    #expect(DoubleTapStore(preferences: preferences).choice == choice)
  }
}
