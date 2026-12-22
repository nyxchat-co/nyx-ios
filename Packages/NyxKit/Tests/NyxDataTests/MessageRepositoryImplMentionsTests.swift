import Foundation
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// What a mention of us does to the conversation row: the mark on the chat list, and how an edit
/// moves it. A mention never notifies through a mute, so the row keeps no alert state.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplMentionsTests {
  static let groupId = "group-uuid-1"
  static let senderDid = "did:key:zSender"
  static let ourDid = "did:key:zOurs"
  static let text = "hi @Ours and @Bob"
  static let ours = Mention(start: 3, len: 5, did: ourDid)
  static let other = Mention(start: 13, len: 4, did: "did:key:zBob")

  let harness: MessageHarness

  init() async throws {
    harness = try MessageHarness()
    try await harness.db.insert(
      conversationRecord(
        id: Self.groupId, type: .group,
        participants: [
          participant(Self.senderDid, "Sender", isCurrentUser: false),
          participant("did:peer:me", "Me", isCurrentUser: true),
        ]))
    _ = try await harness.db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.groupId, groupDid: Self.ourDid, displayName: "Ours", isSelf: true,
        addedAt: 1_000, adminDid: Self.ourDid))
  }

  private func receive(_ id: String, _ mentions: [Mention]) async throws -> IncomingSave {
    var incoming = message(
      id, in: Self.groupId, from: Self.senderDid, content: Self.text, status: .delivered)
    incoming.mentions = mentions
    // A received row has a local id of its own, and the frame's id as its wire id
    incoming.id = "local-\(id)"
    incoming.wireId = id
    return try await harness.repository.saveIncomingMessage(incoming)
  }

  private func conversation() async throws -> ConversationRecord {
    try #require(try await harness.db.conversations.getConversationById(Self.groupId))
  }

  private func row(_ wireId: String) async throws -> MessageRecord {
    try #require(
      try await harness.db.messages.findBySenderAndWireId(
        senderDid: Self.senderDid, wireId: wireId))
  }

  private func readEverything() async throws {
    _ = try await harness.db.messages.markIncomingAsRead(
      conversationId: Self.groupId, currentUserId: "did:peer:me")
    try await harness.db.conversations.recountUnread(
      conversationId: Self.groupId, currentUserId: "did:peer:me")
  }

  @Test("a mention of us marks the chat until it is read, and the next one marks it afresh")
  func marksUntilRead() async throws {
    #expect(try await receive("m1", [Self.ours]) == IncomingSave(stored: true))
    _ = try await receive("m2", [Self.ours])
    #expect(try await conversation().unreadMention)

    try await readEverything()
    #expect(try await conversation().unreadMention == false)
    _ = try await receive("m3", [Self.ours])
    #expect(try await conversation().unreadMention)
  }

  @Test("a message with no mention of us does not mark the chat, and a later mention does")
  func plainMessagesDoNotMark() async throws {
    _ = try await receive("m1", [Self.other])
    _ = try await receive("m2", [])
    #expect(try await conversation().unreadMention == false)

    _ = try await receive("m3", [Self.ours])
    #expect(try await conversation().unreadMention)
    // a message of any kind that lands later leaves the mark where it is
    _ = try await receive("m4", [])
    #expect(try await conversation().unreadMention)
  }

  @Test("the mark goes when nothing is left unread and stays while something is")
  func markFollowsTheRecount() async throws {
    _ = try await receive("m1", [Self.ours])
    _ = try await receive("m2", [])
    _ = try await harness.db.messages.markIncomingAsRead(
      conversationId: Self.groupId, currentUserId: "did:peer:me")
    try await harness.db.messages.insertMessage(
      MessageMapper.toEntity(
        message("m3", in: Self.groupId, from: Self.senderDid, status: .delivered)))

    try await harness.db.conversations.recountUnread(
      conversationId: Self.groupId, currentUserId: "did:peer:me")
    #expect(try await conversation().unreadCount == 1)
    #expect(try await conversation().unreadMention)

    try await readEverything()
    #expect(try await conversation().unreadCount == 0)
    #expect(try await conversation().unreadMention == false)
  }

  @Test("the chat list shows the mark only while something is unread")
  func listMarkNeedsAnUnreadMessage() async throws {
    _ = try await receive("m1", [Self.ours])
    let record = try await conversation()
    #expect(ConversationMapper.toDomainModel(record).showsMentionMark)

    var read = record
    read.unreadCount = 0
    #expect(ConversationMapper.toDomainModel(read).showsMentionMark == false)
  }

  // MARK: Edits

  private func edit(_ id: String, text: String = Self.text, mentions: [Mention]) async throws {
    let target = try await row(id)
    _ = try await MessageControlOps.applyEdit(
      messageStore: harness.db.messages, target: target, authorDid: Self.senderDid,
      edit: MessageEditBody(id: id, at: 10, text: text, mentions: mentions))
  }

  @Test("an edit that adds a mention of us to an unread message marks the chat")
  func editMarksAnUnreadRow() async throws {
    _ = try await receive("m1", [])
    #expect(try await conversation().unreadMention == false)

    try await edit("m1", mentions: [Self.ours])

    #expect(try await conversation().unreadMention)
    let edited = try await row("m1")
    #expect(MentionsCodec.decode(stored: edited.mentions, text: edited.content) == [Self.ours])
  }

  @Test("an edit that adds a mention of us to a read message marks nothing")
  func editLeavesAReadRow() async throws {
    _ = try await receive("m1", [])
    try await readEverything()

    try await edit("m1", mentions: [Self.ours])

    #expect(try await conversation().unreadMention == false)
  }

  @Test("an edit that takes the mention away leaves the mark until the chat is read")
  func editKeepsTheMark() async throws {
    _ = try await receive("m1", [Self.ours])

    try await edit("m1", mentions: [])

    #expect(try await conversation().unreadMention)
    #expect(try await row("m1").mentions == nil)
  }

  @Test("a direct chat keeps no mentions, whatever an edit carries")
  func directEditDropsMentions() async throws {
    try await harness.db.insert(
      conversationRecord(
        id: "direct-1", type: .direct,
        participants: [participant(Self.senderDid, "Sender", isCurrentUser: false)]))
    try await harness.db.messages.insertMessage(
      MessageMapper.toEntity(
        message("d1", in: "direct-1", from: Self.senderDid, content: Self.text, status: .delivered))
    )

    try await edit("d1", mentions: [Self.ours])

    #expect(try await harness.db.messages.getMessageById("d1")?.mentions == nil)
  }

  @Test("a message goes out with its mentions in the body, after the text, and the row keeps them")
  func sentWithMentions() async throws {
    harness.socket.connected = true
    try await harness.db.insert(
      conversationRecord(
        id: "direct-1", type: .direct,
        participants: [
          participant("did:key:zMe", "Me", isCurrentUser: true),
          participant(Self.senderDid, "Sender", isCurrentUser: false),
        ]))
    var outgoing = message("out-1", in: "direct-1", from: "did:key:zMe", content: Self.text)
    outgoing.mentions = [Self.ours, Self.other]

    _ = try await harness.repository.sendMessage(outgoing)

    let body = try #require(harness.navia.chatPacks.first?.envelope.optJSONObject("body"))
    #expect(
      body.serialized()
        == #"{"text":"hi @Ours and @Bob","mentions":[{"start":3,"len":5,"did":"did:key:zOurs"},{"start":13,"len":4,"did":"did:key:zBob"}]}"#
    )
    let stored = try #require(try await harness.db.messages.getMessageById("out-1"))
    #expect(
      MentionsCodec.decode(stored: stored.mentions, text: stored.content) == outgoing.mentions)
  }

  @Test("a stored row whose range no longer fits its text reads back without mentions")
  func staleRowReadsPlain() async throws {
    var stored = MessageMapper.toEntity(
      message("m1", in: Self.groupId, from: Self.senderDid, content: "hello", status: .delivered))
    stored.mentions = MentionsCodec.encode([Self.ours])

    #expect(try MessageMapper.toDomainModel(stored).mentions.isEmpty)
  }
}
