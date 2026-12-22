import NyxTestSupport
import Testing

@testable import NyxPersistence

/// The reminders on the notes of the Note to self chat.
@Suite(.timeLimit(.minutes(1)))
struct MessageStoreReminderTests {
  private let storage: StoreDatabase
  private let messages: MessageStore

  init() async throws {
    storage = try StoreDatabase()
    messages = storage.messages
    try await storage.conversations.insertConversation(conversation("note", type: "NOTE_TO_SELF"))
    try await storage.conversations.insertConversation(conversation("direct", type: "DIRECT"))
    for (id, chat) in [("n1", "note"), ("n2", "note"), ("d1", "direct")] {
      try await messages.insertMessage(
        MessageRecord(
          id: id, wireId: id, conversationId: chat, senderId: "me", content: "hi", timestamp: 1,
          status: "SENT", type: "TEXT"))
    }
  }

  private func conversation(_ id: String, type: String) -> ConversationRecord {
    ConversationRecord(
      id: id, displayName: id, participants: "[]", timestamp: 1, type: type, status: "ACTIVE")
  }

  @Test("a reminder goes on a live note of the Note to self chat only")
  func onlyOnNotes() async throws {
    let note = try await messages.setReminder(messageId: "n1", remindAt: 10, repeat: "daily")
    let chat = try await messages.setReminder(messageId: "d1", remindAt: 10, repeat: "daily")
    let missing = try await messages.setReminder(messageId: "gone", remindAt: 10, repeat: "daily")

    #expect([note, chat, missing] == [1, 0, 0])
    #expect(try await messages.getReminders().rows.map(\.messageId) == ["n1"])
  }

  @Test("a deleted note takes no reminder, and a reminder does not outlive its note")
  func deletedNote() async throws {
    _ = try await messages.setReminder(messageId: "n1", remindAt: 10, repeat: "none")
    let row = try #require(try await messages.getMessageById("n1"))

    try await messages.deleteMessage(row)

    #expect(try await messages.getReminders().rows.isEmpty)
    #expect(try await messages.setReminder(messageId: "n1", remindAt: 10, repeat: "none") == 0)
  }

  @Test("setting a reminder again replaces it, and nil takes it off")
  func replaceAndRemove() async throws {
    _ = try await messages.setReminder(messageId: "n1", remindAt: 10, repeat: "none")
    _ = try await messages.setReminder(messageId: "n1", remindAt: 20, repeat: "monthly")
    let replaced = try await messages.getReminders().rows

    _ = try await messages.setReminder(messageId: "n1", remindAt: nil, repeat: nil)

    #expect(replaced.map(\.remindAt) == [20])
    #expect(replaced.map(\.repeat) == ["monthly"])
    #expect(try await messages.getReminders().rows.isEmpty)
  }

  @Test("a reminder that fired is cleared when it does not repeat, and kept when it does")
  func clearsFiredOneTimeOnly() async throws {
    _ = try await messages.setReminder(messageId: "n1", remindAt: 10, repeat: "none")
    _ = try await messages.setReminder(messageId: "n2", remindAt: 10, repeat: "weekly")

    try await messages.clearFiredReminders(before: 10)

    #expect(try await messages.getReminders().rows.map(\.messageId) == ["n2"])
  }

  @Test("the stream holds the reminders with the mute of the chat, and follows both")
  func stream() async throws {
    _ = try await messages.setReminder(messageId: "n1", remindAt: 10, repeat: "none")
    var iterator = messages.observeReminders().makeAsyncIterator()

    let first = try #require(try await iterator.next())
    try await storage.conversations.updateMuteStatus(conversationId: "note", mutedUntil: .max)
    let muted = try #require(try await iterator.next())
    _ = try await messages.setReminder(messageId: "n2", remindAt: 5, repeat: "daily")
    let more = try #require(try await iterator.next())

    #expect(first.mutedUntil == nil)
    #expect(muted.mutedUntil == .max)
    #expect(more.rows.map(\.messageId) == ["n2", "n1"])
  }

  @Test("the rows say whether the Note to self chat is hidden, and follow it")
  func hidden() async throws {
    _ = try await messages.setReminder(messageId: "n1", remindAt: 10, repeat: "none")
    var iterator = messages.observeReminders().makeAsyncIterator()

    let shown = try #require(try await iterator.next())
    try await storage.conversations.setHidden(ids: ["note"], hidden: true)
    let hidden = try #require(try await iterator.next())

    #expect(shown.hidden == false)
    #expect(hidden.hidden == true)
  }
}
