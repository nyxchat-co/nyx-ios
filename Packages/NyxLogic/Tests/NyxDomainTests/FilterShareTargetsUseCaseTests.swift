import Testing

@testable import NyxDomain

/// `FilterShareTargetsUseCase`: nyx-android's `FilterShareTargetsUseCaseTest`, case for case,
/// under its names.
@Suite
struct FilterShareTargetsUseCaseTests {
  private let filter = FilterShareTargetsUseCase()

  private func conversation(
    _ id: String,
    _ name: String,
    type: ConversationType = .group,
    status: ConversationStatus = .active,
    pinned: Bool = false,
    updatedAt: Int64 = 0
  ) -> Conversation {
    Conversation(
      id: id, name: name, participants: [], lastMessage: nil, unreadCount: 0, isPinned: pinned,
      createdAt: 0, updatedAt: updatedAt, type: type, status: status,
      avatarUrl: nil)
  }

  @Test("should offer only active conversations")
  func offersOnlyActive() {
    let targets = filter(conversations: [
      conversation("active", "Active"),
      conversation("pending", "Pending", type: .whistle, status: .pending),
      conversation("closed-whistle", "Closed whistle", type: .whistle, status: .closed),
      conversation("left-group", "Left group", status: .closed),
      conversation("pending-group", "Pending group", status: .pending),
    ])

    #expect(targets.chats.map(\.id) == ["active"])
    #expect(targets.whistles.isEmpty)
  }

  @Test("should offer the stored note to self first, and a stand-in before it exists")
  func offersTheNoteFirst() {
    let stored = conversation("note", "", type: .noteToSelf)
    let withNote = filter(conversations: [conversation("group", "Group"), stored])
    let withoutNote = filter(conversations: [conversation("group", "Group")])

    #expect(withNote.note?.id == "note")
    #expect(withNote.chats.map(\.id) == ["group"])
    #expect(withoutNote.note == Conversation.noteToSelf())
  }

  @Test("should match the note to self by its localized title")
  func matchesTheNoteByTitle() {
    let all = [conversation("a", "Family trip")]

    #expect(filter(conversations: all, query: "NOTE", noteTitle: "Note to self").note != nil)
    #expect(filter(conversations: all, query: "family", noteTitle: "Note to self").note == nil)
    #expect(
      filter(conversations: all, query: "family", noteTitle: "Note to self").chats.map(\.id)
        == ["a"])
  }

  @Test("should keep whistles apart from chats")
  func keepsWhistlesApart() {
    let targets = filter(conversations: [
      conversation("group", "Group"),
      conversation("whistle", "Newsroom", type: .whistle),
    ])

    #expect(targets.chats.map(\.id) == ["group"])
    #expect(targets.whistles.map(\.id) == ["whistle"])
  }

  @Test("should list pinned first, then the most recent")
  func pinnedThenRecent() {
    let targets = filter(conversations: [
      conversation("old", "Old", updatedAt: 1),
      conversation("new", "New", updatedAt: 9),
      conversation("pinned", "Pinned", pinned: true, updatedAt: 0),
    ])

    #expect(targets.chats.map(\.id) == ["pinned", "new", "old"])
  }

  @Test("should search the conversation name, ignoring case and surrounding space")
  func searchesTheName() {
    let all = [conversation("a", "Family trip"), conversation("b", "Work")]

    #expect(filter(conversations: all, query: "  FAMILY ").chats.map(\.id) == ["a"])
    #expect(filter(conversations: all, query: "zzz", noteTitle: "Note to self").isEmpty)
    #expect(filter(conversations: all, query: "   ").chats.count == 2)
  }

  @Test("should list no chats when no conversation is active")
  func noChatsWhenNoneActive() {
    #expect(filter(conversations: []).chats.isEmpty)
    #expect(filter(conversations: [conversation("x", "X", status: .pending)]).chats.isEmpty)
  }

  @Test("the query is cut at 100 code units, as Kotlin's take(100) cuts it")
  func queryIsCut() {
    let name = String(repeating: "a", count: 100)
    let all = [conversation("a", name)]

    // A query one unit longer than the name still finds it, as its last unit is dropped
    #expect(filter(conversations: all, query: name + "z").chats.map(\.id) == ["a"])
  }

  @Test("a name that differs only by Kotlin's case rules is matched as Kotlin matches it")
  func matchesAsKotlin() {
    let all = [conversation("a", "Ана и Марко")]

    #expect(filter(conversations: all, query: "АНА").chats.map(\.id) == ["a"])
    #expect(filter(conversations: all, query: "ss").isEmpty)
  }
}
