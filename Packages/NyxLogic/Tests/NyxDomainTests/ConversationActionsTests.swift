import Testing

@testable import NyxDomain

/// Which actions a selection of conversations offers, for the selection bar and the sheet of one
/// row: nyx-android's `ConversationActionsTest`.
struct ConversationActionsTests {
  private func conversation(
    _ id: String, type: ConversationType = .direct, status: ConversationStatus = .active,
    unread: Int = 0, pinned: Bool = false, muted: Bool = false, archived: Bool = false,
    markedUnread: Bool = false
  ) -> Conversation {
    Conversation(
      id: id, name: id, participants: [], lastMessage: nil, unreadCount: unread, isPinned: pinned,
      mutedUntil: muted ? .max : nil, createdAt: 0, updatedAt: 0, type: type, status: status,
      avatarUrl: nil, markedUnread: markedUnread, isArchived: archived)
  }

  private func available(_ rows: Conversation..., inHiddenList: Bool = false)
    -> [ConversationAction]
  {
    ConversationActions.available(selection: rows, inHiddenList: inHiddenList)
  }

  @Test("should offer nothing for an empty selection")
  func empty() {
    #expect(ConversationActions.available(selection: []).isEmpty)
  }

  @Test("should offer a chat pin, mute, archive, mark unread, hide and delete, in that order")
  func chatOrder() {
    #expect(
      available(conversation("chat")) == [.pin, .mute, .archive, .markUnread, .hide, .delete])
  }

  @Test("should offer neither call nor forward anywhere")
  func noCallOrForward() {
    #expect(ConversationAction.allCases.count == 12)
    #expect(
      Set(ConversationAction.allCases)
        == [
          .pin, .unpin, .mute, .unmute, .archive, .unarchive, .markRead, .markUnread, .hide,
          .unhide, .closeWhistle, .delete,
        ])
  }

  @Test("should offer unpin only when every selected row is pinned")
  func unpin() {
    let pinned = conversation("a", pinned: true)
    #expect(available(pinned, conversation("b", type: .group, pinned: true)).contains(.unpin))
    #expect(available(pinned, conversation("b", type: .group)).contains(.pin))
    #expect(!available(pinned, conversation("b", type: .group)).contains(.unpin))
  }

  @Test("should mute a mixed selection and unmute when every row is muted")
  func muteMixed() {
    let chat = conversation("a")
    #expect(available(chat, conversation("b", type: .group, muted: true)).contains(.mute))
    #expect(
      available(conversation("a", muted: true), conversation("b", type: .group, muted: true))
        .contains(.unmute))
  }

  @Test(
    "should archive a mixed selection, unarchive when all are archived, none in the hidden list")
  func archive() {
    let archived = conversation("a", archived: true)
    #expect(available(archived, conversation("b")).contains(.archive))
    #expect(
      available(archived, conversation("b", type: .group, archived: true)).contains(.unarchive))
    #expect(available(conversation("w", type: .whistle)).contains(.archive))
    #expect(!available(conversation("c"), inHiddenList: true).contains(.archive))
  }

  @Test("should offer mark read for a row with an unread message or marked unread by hand")
  func markRead() {
    #expect(available(conversation("a", unread: 2), conversation("b")).contains(.markRead))
    #expect(available(conversation("a", markedUnread: true)).contains(.markRead))
    #expect(!available(conversation("a", unread: 2), conversation("b")).contains(.markUnread))
  }

  @Test("should offer a whistle close while any is open, and never pin or mark unread")
  func whistle() {
    let whistle = conversation("w", type: .whistle)
    let actions = available(whistle)
    #expect(actions == [.mute, .archive, .closeWhistle, .hide, .delete])
    #expect(!actions.contains(.pin) && !actions.contains(.unpin))
    #expect(!actions.contains(.markUnread) && !actions.contains(.markRead))
    #expect(!available(conversation("w", type: .whistle, status: .closed)).contains(.closeWhistle))
  }

  @Test("should offer a whistle with an unread message mark read")
  func whistleUnread() {
    #expect(available(conversation("w", type: .whistle, unread: 1)).contains(.markRead))
  }

  @Test("should offer a mixed selection of a whistle and a chat no close and no pin")
  func whistleAndChat() {
    let actions = available(conversation("w", type: .whistle), conversation("c"))
    #expect(!actions.contains(.closeWhistle))
    #expect(!actions.contains(.pin) && !actions.contains(.unpin))
  }

  @Test("should offer the note to self hide and delete only, alone or in a selection")
  func noteToSelf() {
    let note = conversation("note", type: .noteToSelf, pinned: true)

    #expect(available(note) == [.hide, .delete])
    #expect(available(note, conversation("chat")) == [.hide, .delete])
    #expect(available(note, inHiddenList: true) == [.unhide, .delete])
  }

  @Test("should swap hide for unhide in the hidden list")
  func hiddenList() {
    let actions = available(conversation("chat"), inHiddenList: true)
    #expect(actions.contains(.unhide))
    #expect(!actions.contains(.hide))
  }

  @Test("should ask one confirmation for delete and close, and for no other action")
  func destructive() {
    #expect(Set(ConversationAction.allCases.filter(\.isDestructive)) == [.delete, .closeWhistle])
  }
}
