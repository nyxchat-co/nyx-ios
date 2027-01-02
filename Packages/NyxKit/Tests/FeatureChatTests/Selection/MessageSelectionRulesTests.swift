import NyxDesignSystem
import NyxDomain
import Testing

@testable import FeatureChat

/// What a selection of messages allows: nyx-android's `MessageSelectionRulesTest`.
struct MessageSelectionRulesTests {
  private static let me = "did:peer:2.Ez6LSme"

  private static func message(
    _ id: String = "m", _ type: MessageType = .text, content: String = "hi",
    at timestamp: Int64 = 1,
    status: MessageStatus = .sent, sender: String = me, deleted: Bool = false,
    viewOnce: Bool = false
  ) -> Message {
    Message(
      id: id, conversationId: "c", senderId: sender, content: content, timestamp: timestamp,
      status: status, type: type, deletedAt: deleted ? 9 : nil, viewOnce: viewOnce)
  }

  private static func chat(_ type: ConversationType, _ status: ConversationStatus = .active)
    -> Conversation
  {
    Conversation(
      id: "c", name: nil, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: type, status: status, avatarUrl: nil)
  }

  private static func isMine(_ message: Message) -> Bool { message.senderId == me }

  private static func actions(
    _ selected: [Message], _ chat: Conversation, canReply: Bool = true
  ) -> [MessageAction] {
    MessageSelectionRules.actionsOf(selected, in: chat, canReply: canReply, isOwn: isMine)
  }

  @Test(
    "offers Remind me for a note, Edit and Remove for a note with a reminder, and neither elsewhere"
  )
  func reminderActions() {
    let note = Self.chat(.noteToSelf)
    var reminded = Self.message()
    reminded.reminder = NoteReminder(at: 5, repeats: .daily)

    #expect(Self.actions([Self.message()], note).contains(.remind))
    #expect(
      Self.actions([reminded], note).filter { $0 != .copy && $0 != .selectText }.suffix(3)
        == [.editReminder, .removeReminder, .delete])
    #expect(!Self.actions([reminded], note).contains(.remind))
    #expect(!Self.actions([Self.message()], Self.chat(.direct)).contains(.remind))
    #expect(!Self.actions([Self.message(deleted: true)], note).contains(.remind))
    #expect(!Self.actions([Self.message(), Self.message("b")], note).contains(.remind))
  }

  @Test("offers no pin where the chat takes no action on this device")
  func noPinWhereNotSetUp() {
    #expect(
      MessageSelectionRules.actionsOf(
        [Self.message()], in: Self.chat(.direct), canReply: false, isOwn: Self.isMine,
        takesActions: false) == [.copy, .selectText, .forward, .delete])
  }

  @Test(
    "offers copy, select text, edit, forward, pin and delete in that order, select text for one message only, and nothing for no selection"
  )
  func actions() {
    #expect(
      Self.actions([Self.message()], Self.chat(.direct))
        == [.copy, .selectText, .edit, .forward, .pin, .delete])
    #expect(
      Self.actions([Self.message(), Self.message("b")], Self.chat(.direct))
        == [.copy, .forward, .delete])
    #expect(Self.actions([], Self.chat(.direct)).isEmpty)
  }

  @Test(
    "offers no copy unless every message is a text with something in it",
    arguments: [
      [message(), message("b", .image, content: "")],
      [message(deleted: true)], [message(viewOnce: true)], [message(content: " \n")],
    ])
  func noCopy(_ selected: [Message]) {
    #expect(MessageSelectionRules.copyText(selected) == nil)
    #expect(!Self.actions(selected, Self.chat(.direct)).contains(.copy))
    #expect(!Self.actions(selected, Self.chat(.direct)).contains(.selectText))
  }

  @Test("copies the texts in the order they were sent, one to a line")
  func copyOrder() {
    let selected = [
      Self.message("b", content: "second", at: 2), Self.message("a", content: "first", at: 1),
    ]
    #expect(MessageSelectionRules.copyText(selected) == "first\nsecond")
  }

  @Test(
    "forward is offered only from a chat that forwards, for messages that forward, up to 30",
    arguments: [
      (Array(repeating: message(), count: 30), chat(.direct), true),
      (Array(repeating: message(), count: 31), chat(.direct), false),
      ([message()], chat(.whistle), false),
      ([message(), message(deleted: true)], chat(.group), false),
      ([message(status: .scheduled)], chat(.direct), false),
    ])
  func forward(_ selected: [Message], _ chat: Conversation, _ offered: Bool) {
    #expect(MessageSelectionRules.canForward(selected, from: chat) == offered)
  }

  @Test(
    "delete for everyone is offered only for our own live messages in an active direct chat or group",
    arguments: [
      ([message()], chat(.direct), true),
      ([message(), message("b")], chat(.group), true),
      ([message(), message("b", sender: "did:peer:2.Ez6LSother")], chat(.direct), false),
      ([message(deleted: true)], chat(.direct), false),
      ([message("s", .system)], chat(.direct), false),
      ([message(status: .scheduled)], chat(.direct), false),
      ([message()], chat(.whistle), false),
      ([message()], chat(.noteToSelf), false),
      ([message()], chat(.direct, .closed), false),
    ])
  func deleteForEveryone(_ selected: [Message], _ chat: Conversation, _ offered: Bool) {
    #expect(
      MessageSelectionRules.canDeleteForEveryone(selected, in: chat, isOwn: Self.isMine) == offered)
  }

  @Test(
    "edit is offered for exactly one text of ours that can still be edited",
    arguments: [
      ([message()], chat(.direct), true),
      ([message()], chat(.group), true),
      ([message(), message("b")], chat(.direct), false),
      ([message(sender: "did:peer:2.Ez6LSother")], chat(.direct), false),
      ([message("i", .image, content: "caption")], chat(.direct), false),
      ([message("s", .system)], chat(.direct), false),
      ([message(deleted: true)], chat(.direct), false),
      ([message(viewOnce: true)], chat(.direct), false),
      ([message(status: .scheduled)], chat(.direct), false),
      ([message()], chat(.whistle), false),
      ([message()], chat(.noteToSelf), false),
      ([message()], chat(.direct, .closed), false),
    ])
  func edit(_ selected: [Message], _ chat: Conversation, _ offered: Bool) {
    let target = MessageSelectionRules.editTarget(
      selected, in: chat, canReply: true, isOwn: Self.isMine)
    #expect((target != nil) == offered)
    #expect(Self.actions(selected, chat).contains(.edit) == offered)
  }

  @Test("edit is not offered while the composer cannot take it: searching, editing, held")
  func noEditWithoutComposer() {
    let selected = [Self.message()]
    #expect(
      MessageSelectionRules.editTarget(
        selected, in: Self.chat(.direct), canReply: false, isOwn: Self.isMine) == nil)
    #expect(
      Self.actions(selected, Self.chat(.direct), canReply: false) == [
        .copy, .selectText, .forward, .pin, .delete,
      ])
  }

  @Test(
    "the reaction picker is for exactly one message of a chat that takes reactions, ours or theirs",
    arguments: [
      ([message("a", sender: "did:peer:2.Ez6LSother")], chat(.direct), "a"),
      ([message("a")], chat(.group), "a"),
      ([message("a"), message("b")], chat(.direct), nil),
      ([], chat(.direct), nil),
      ([message("a", deleted: true)], chat(.direct), nil),
      ([message("a", .system)], chat(.direct), nil),
      ([message("a")], chat(.whistle), nil),
      ([message("a")], chat(.noteToSelf), nil),
      ([message("a")], chat(.direct, .closed), nil),
    ] as [([Message], Conversation, String?)])
  func reactionTarget(_ selected: [Message], _ chat: Conversation, _ id: String?) {
    #expect(MessageSelectionRules.reactionTarget(selected, in: chat)?.id == id)
  }

  @Test("the reaction picker needs a conversation")
  func reactionTargetWithoutConversation() {
    #expect(MessageSelectionRules.reactionTarget([Self.message()], in: nil) == nil)
  }

  @Test("offers Save and Share after Forward, each as the export menu lists it, for one message")
  func saveAndShare() {
    let actions = { (selected: [Message], exports: [ExportAction]) in
      MessageSelectionRules.actionsOf(
        selected, in: Self.chat(.direct), canReply: false, isOwn: Self.isMine, exports: exports)
    }
    let photo = Self.message("m", .image, content: "")

    #expect(actions([photo], [.share, .save]) == [.forward, .save, .share, .pin, .delete])
    #expect(actions([photo], [.save]) == [.forward, .save, .pin, .delete])
    #expect(actions([photo], []) == [.forward, .pin, .delete])
    #expect(actions([photo, Self.message("b")], [.save, .share]) == [.forward, .delete])
  }

  private static func withItems(
    _ states: [TransferState], viewOnce: Bool = false, deleted: Bool = false
  ) -> Message {
    var message = message("m", .image, content: "", deleted: deleted, viewOnce: viewOnce)
    message.attachments = states.enumerated().map { index, state in
      Attachment(
        id: "a\(index)", index: index, kind: .image, mediaType: "image/jpeg", sniffedType: nil,
        filename: nil, size: 10, width: 4, height: 3, durationMs: nil, transferState: state,
        transferredBytes: 0, peerFetchState: nil)
    }
    return message
  }

  @Test(
    "Save and Share act on the pressed attachment, else on the only one that can be exported",
    arguments: [
      ([withItems([.available, .available])], "a1", "a1"),
      ([withItems([.available, .available])], nil, nil),
      ([withItems([.available])], nil, "a0"),
      ([withItems([.remote, .available])], nil, "a1"),
      ([withItems([.remote, .available])], "a0", nil),
      ([withItems([.remote])], nil, nil),
      ([withItems([.available], viewOnce: true)], "a0", nil),
      ([withItems([.available], deleted: true)], nil, nil),
      ([withItems([.available]), message("b")], "a0", nil),
    ] as [([Message], String?, String?)])
  func exportTarget(_ selected: [Message], _ pressed: String?, _ target: String?) {
    let found = MessageSelectionRules.exportTarget(
      selected, pressed: pressed, canExport: true, isWhistle: false, isOwn: Self.isMine)
    #expect(found?.id == target)
  }

  @Test("no attachment leaves a chat that lets nothing out")
  func noExportTargetWhereNothingLeaves() {
    #expect(
      MessageSelectionRules.exportTarget(
        [Self.withItems([.available])], pressed: "a0", canExport: false, isWhistle: false,
        isOwn: Self.isMine) == nil)
  }

  @Test("a scheduled row is left out of a selection")
  func scheduledIsNotSelectable() {
    let sent = ChatRow.MessageRow(
      id: "a", senderId: Self.me, content: "", time: "", status: .sent, isOwn: true,
      startsRun: true)
    let scheduled = ChatRow.MessageRow(
      id: "b", senderId: Self.me, content: "", time: "", status: .scheduled, isOwn: true,
      startsRun: true, scheduledAt: 5)
    #expect(MessageSelectionRules.isSelectable(sent))
    #expect(!MessageSelectionRules.isSelectable(scheduled))
  }
}
