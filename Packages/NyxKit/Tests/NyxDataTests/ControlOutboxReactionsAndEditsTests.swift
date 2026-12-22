import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// `react` and `editMessage` of `ControlOutboxRepositoryImpl`: the port of nyx-android's
/// `ControlOutboxReactionEditTest`. The row is what is owed, the frame is built from the message
/// when it is sent.
@Suite(.timeLimit(.minutes(1)))
struct ControlOutboxReactionsAndEditsTests {
  private static let chat = "c1"
  private static let ours = "did:peer:2.EzOurs"
  private static let peer = "did:peer:2.EzPeer"
  private static let third = "did:peer:2.EzThird"
  private static let now: Int64 = 1_700_000_000_000

  private let db: TestDatabase
  private let wire = ScriptedControlWire()
  private let clock = ManualClock(wallMillis: ControlOutboxReactionsAndEditsTests.now)
  private let unpacked = OSAllocatedUnfairLock(initialState: [String]())
  private let repository: ControlOutboxRepositoryImpl

  init() async throws {
    let db = try TestDatabase()
    let unpacked = unpacked
    self.db = db
    repository = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account, chatDeletes: db.chatDeleteOutbox,
      transaction: GRDBTransactionRunner(database: db.database), wire: wire,
      removePacked: { id in
        try Task.checkCancellation()
        unpacked.withLock { $0.append(id) }
      }, clock: clock,
      log: RecordingLogSink().log(.chat))
    try await db.insert(
      conversationRecord(
        id: Self.chat,
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true, role: .owner),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ], timestamp: 1_000))
  }

  private var rows: [MessageControlOutboxRecord] {
    get async throws { try await MessageControlOutboxStore(database: db.database).getAll() }
  }

  private func store(_ id: String, from sender: String, content: String = "zdravo") async throws {
    try await db.store(message(id, in: Self.chat, from: sender, content: content, status: .sent))
  }

  @Test("a pin counter at Int64.max is dropped, so a local unpin after it does not trap")
  func unpinAfterAHostilePin() async throws {
    try await store("m1", from: Self.peer)
    #expect(try await repository.setPin(messageId: "m1", until: 0) == .pinned)
    let target = try #require(try await db.messages.getMessageById("m1"))
    #expect(
      try await MessageControlOps.applyPin(
        messageStore: db.messages, target: target, actorDid: Self.peer, until: 0, at: Int64.max,
        now: Self.now) == false)
    #expect(try await repository.setPin(messageId: "m1", until: nil) == .unpinned)
  }

  private func sentBodies() throws -> [JSONObject] {
    try wire.sent.map { try #require(try JSONObject(parsing: $0.envelope).optJSONObject("body")) }
  }

  private func givenGroup() async throws {
    try await db.execute("UPDATE conversations SET type = 'GROUP'")
    for (did, isSelf) in [(Self.ours, true), (Self.peer, false), (Self.third, false)] {
      _ = try await db.groupMembers.insertMember(
        GroupMemberRecord(
          groupId: Self.chat, groupDid: did, displayName: did, isSelf: isSelf, addedAt: 1))
    }
  }

  // MARK: Reactions

  @Test("a reaction is stored, owed to the peer, and sent as the emoji we hold")
  func reactionIsOwedAndSent() async throws {
    try await store("m1", from: Self.peer)

    #expect(try await repository.react(messageId: "m1", emoji: "👍") == .set)

    let stored = try #require(
      try await db.messages.getReaction(messageId: "m1", reactorDid: Self.ours))
    #expect(stored.emoji == "👍")
    #expect(try await rows.map(\.kind) == ["REACTION"])
    _ = try await repository.flush()
    #expect(wire.sent.map(\.to) == [Self.peer])
    let body = try #require(try sentBodies().first)
    #expect(body.optString("id", fallback: "") == "m1")
    #expect(body.optString("from", fallback: "") == Self.peer)
    #expect(body.optString("emoji", fallback: "") == "👍")
    #expect(body.optLong("at", fallback: 0) == stored.at)
    #expect(try await rows.isEmpty)
  }

  @Test("the same emoji again takes the reaction back, and a removal is sent without an emoji")
  func tapAgainRemoves() async throws {
    try await store("m1", from: Self.peer)
    _ = try await repository.react(messageId: "m1", emoji: "👍")
    let first = try #require(
      try await db.messages.getReaction(messageId: "m1", reactorDid: Self.ours))

    #expect(try await repository.react(messageId: "m1", emoji: "👍") == .removed)

    let kept = try #require(
      try await db.messages.getReaction(messageId: "m1", reactorDid: Self.ours))
    #expect(kept.emoji == nil)
    #expect(kept.at > first.at)
    #expect(try await rows.count == 1)
    _ = try await repository.flush()
    let body = try #require(try sentBodies().first)
    #expect(body.optString("emoji", fallback: "") == "")
    #expect(body.optLong("at", fallback: 0) == kept.at)
  }

  @Test(
    "a different emoji replaces the one we hold, and its counter moves on within one clock tick")
  func replaceMovesTheCounterOn() async throws {
    try await store("m1", from: Self.peer)
    _ = try await repository.react(messageId: "m1", emoji: "👍")
    let first = try #require(
      try await db.messages.getReaction(messageId: "m1", reactorDid: Self.ours))

    #expect(try await repository.react(messageId: "m1", emoji: "❤️") == .set)

    let second = try #require(
      try await db.messages.getReaction(messageId: "m1", reactorDid: Self.ours))
    #expect(second.emoji == "❤️")
    #expect(second.at == first.at + 1)
  }

  @Test("a group reaction is owed to every other member")
  func groupReaction() async throws {
    try await givenGroup()
    try await store("m1", from: Self.peer)

    _ = try await repository.react(messageId: "m1", emoji: "😂")

    #expect(Set(try await rows.map(\.recipientDid)) == [Self.peer, Self.third])
  }

  @Test(
    "a reaction on an unknown, deleted or scheduled message, in a whistle or a closed chat, or with a bad emoji, is refused",
    arguments: [
      ("nobody", "👍", ""),
      ("m1", "👍", "UPDATE messages SET deleted_at = 5"),
      ("m1", "👍", "UPDATE messages SET status = 'SCHEDULED'"),
      ("m1", "👍", "UPDATE conversations SET type = 'WHISTLE'"),
      ("m1", "👍", "UPDATE conversations SET status = 'CLOSED'"),
      ("m1", "no", ""),
    ])
  func reactionRefused(id: String, emoji: String, setup: String) async throws {
    try await store("m1", from: Self.peer)
    if !setup.isEmpty { try await db.execute(setup) }

    #expect(try await repository.react(messageId: id, emoji: emoji) == .refused)

    #expect(try await rows.isEmpty)
    #expect(try await db.messages.getReaction(messageId: "m1", reactorDid: Self.ours) == nil)
  }

  @Test("a reaction owed on a message that was deleted since is dropped without a send")
  func reactionOnADeletedMessage() async throws {
    try await store("m1", from: Self.peer)
    _ = try await repository.react(messageId: "m1", emoji: "👍")
    try await db.execute("UPDATE messages SET deleted_at = 5")

    #expect(try await repository.flush() == ControlFlushSummary(sent: 0, dropped: 1, owed: 0))
    #expect(wire.sent.isEmpty)
  }

  // MARK: Edits

  @Test("an edit whose caller leaves at once still removes the packed copy of the old text")
  func editRunsToTheEndWhenCancelled() async throws {
    try await store("m1", from: Self.ours, content: "pre")
    let repository = repository

    let caller = Task {
      try await repository.editMessage(messageId: "m1", text: "posle", linkPreview: nil)
    }
    caller.cancel()
    _ = try? await caller.value

    #expect(unpacked.withLock { $0 } == ["m1"])
  }

  @Test("an edit stores the text and the counter, owes the peer, and sends the text as it is then")
  func editIsOwedAndSent() async throws {
    try await store("m1", from: Self.ours, content: "pre")

    #expect(
      try await repository.editMessage(messageId: "m1", text: "posle", linkPreview: nil) == .edited)

    let row = try #require(try await db.messages.getMessageById("m1"))
    #expect(row.content == "posle")
    #expect(row.editedAt == Self.now)
    #expect(row.status == MessageStatus.sent.rawValue)
    #expect(unpacked.withLock { $0 } == ["m1"])
    #expect(try await rows.map(\.kind) == ["EDIT"])
    _ = try await repository.flush()
    let body = try #require(try sentBodies().first)
    #expect(body.optString("id", fallback: "") == "m1")
    #expect(body.optString("text", fallback: "") == "posle")
    #expect(body.optLong("at", fallback: 0) == Self.now)
  }

  @Test("a second edit in the same millisecond still counts higher, and one row is owed")
  func secondEditCountsHigher() async throws {
    try await store("m1", from: Self.ours)
    _ = try await repository.editMessage(messageId: "m1", text: "a", linkPreview: nil)

    _ = try await repository.editMessage(messageId: "m1", text: "b", linkPreview: nil)

    #expect(try await db.messages.getMessageById("m1")?.editedAt == Self.now + 1)
    #expect(try await rows.count == 1)
  }

  @Test("an edit keeps the quote, the lifetime and the link preview it was not given")
  func editKeepsTheRest() async throws {
    var reply = message("m1", in: Self.chat, from: Self.ours, content: "pre", status: .sent)
    reply.replyTo = ReplyTo(id: "orig", senderId: Self.peer, kind: .text, text: "lunch?")
    try await db.store(reply)
    try await db.execute("UPDATE messages SET ttl_secs = 60, expires_at = 99999")
    let before = try #require(try await db.messages.getMessageById("m1"))

    _ = try await repository.editMessage(messageId: "m1", text: "posle", linkPreview: nil)

    let after = try #require(try await db.messages.getMessageById("m1"))
    #expect(after.replyQuote == before.replyQuote && after.replyToMessageId == "orig")
    #expect(after.ttlSecs == 60 && after.expiresAt == 99999)
    #expect(after.timestamp == before.timestamp)
  }

  @Test("the same text, a blank one and one past the budget change nothing")
  func editChangesNothing() async throws {
    try await store("m1", from: Self.ours, content: "pre")

    #expect(
      try await repository.editMessage(messageId: "m1", text: "pre", linkPreview: nil) == .unchanged
    )
    #expect(
      try await repository.editMessage(messageId: "m1", text: " \n", linkPreview: nil) == .invalid)
    #expect(
      try await repository.editMessage(
        messageId: "m1", text: String(repeating: "a", count: MessageText.maxChatTextBytes + 1),
        linkPreview: nil) == .invalid)

    #expect(try await rows.isEmpty)
    #expect(unpacked.withLock { $0 }.isEmpty)
    #expect(try await db.messages.getMessageById("m1")?.editedAt == nil)
  }

  @Test(
    "an edit of a message that is not ours, is gone, deleted, scheduled, view-once, or in a whistle or a closed chat is refused",
    arguments: [
      ("nobody", ""),
      ("m2", ""),
      ("m1", "UPDATE messages SET deleted_at = 5"),
      ("m1", "UPDATE messages SET status = 'SCHEDULED'"),
      ("m1", "UPDATE messages SET view_once = 1"),
      ("m1", "UPDATE messages SET type = 'IMAGE'"),
      ("m1", "UPDATE messages SET wire_sender_id = 'did:peer:2.EzOld'"),
      ("m1", "UPDATE conversations SET type = 'WHISTLE'"),
      ("m1", "UPDATE conversations SET status = 'CLOSED'"),
    ])
  func editRefused(id: String, setup: String) async throws {
    try await store("m1", from: Self.ours, content: "pre")
    try await store("m2", from: Self.peer, content: "tvoje")
    if !setup.isEmpty { try await db.execute(setup) }

    #expect(
      try await repository.editMessage(messageId: id, text: "posle", linkPreview: nil) == .refused)

    #expect(try await rows.isEmpty)
    #expect(unpacked.withLock { $0 }.isEmpty)
  }

  @Test("a group edit is owed to the members the message was sent to who are still members")
  func groupEditGoesToItsRecipients() async throws {
    try await givenGroup()
    try await store("m1", from: Self.ours)
    try await db.messages.insertRecipients([
      MessageRecipientRecord(
        messageId: "m1", recipientDid: Self.peer, status: "SENT", updatedAt: 1),
      MessageRecipientRecord(
        messageId: "m1", recipientDid: "did:peer:2.EzLeft", status: "SENT", updatedAt: 1),
    ])

    _ = try await repository.editMessage(messageId: "m1", text: "posle", linkPreview: nil)

    #expect(try await rows.map(\.recipientDid) == [Self.peer])
  }

  @Test("a group message still being sent is owed to every member")
  func groupEditOfASendingMessage() async throws {
    try await givenGroup()
    try await db.store(message("m1", in: Self.chat, from: Self.ours, status: .sending))

    _ = try await repository.editMessage(messageId: "m1", text: "posle", linkPreview: nil)

    #expect(Set(try await rows.map(\.recipientDid)) == [Self.peer, Self.third])
  }

  // MARK: The pass

  @Test("a pass sends the edit first, then the reaction, then the timer")
  func passOrder() async throws {
    try await store("m1", from: Self.ours)
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 60)
    _ = try await repository.react(messageId: "m1", emoji: "👍")
    _ = try await repository.editMessage(messageId: "m1", text: "posle", linkPreview: nil)

    #expect(try await repository.flush().sent == 3)

    let types = try wire.sent.map {
      try JSONObject(parsing: $0.envelope).optString("type", fallback: "")
    }
    #expect(
      types == [
        DIDCommType.messageEdit.rawValue, DIDCommType.reaction.rawValue,
        DIDCommType.chatTimer.rawValue,
      ])
  }

  @Test("every kind of row goes out as its own frame; an unknown kind stays unsent")
  func eachKindIsItsOwnFrame() async throws {
    try await store("m1", from: Self.ours)
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 60)
    _ = try await repository.react(messageId: "m1", emoji: "👍")
    _ = try await repository.editMessage(messageId: "m1", text: "posle", linkPreview: nil)
    let proof = Base64Url.encode((1...UInt8(ContactFingerprint.proofBytes)).map { $0 })
    let merge = ContactMergeBody(
      didNewSelf: "did:peer:2.newSelf", didNewPeer: "did:peer:2.newPeer",
      proof: (1...UInt8(ContactFingerprint.proofBytes)).map { $0 }
    ).encoded().serialized()
    let outbox = MessageControlOutboxStore(database: db.database)
    for (kind, sender, wireId, payload) in [
      (ControlOutboxKind.delete.rawValue, Self.ours, "gone", nil),
      (ControlOutboxKind.confirm.rawValue, "", "", proof),
      (ControlOutboxKind.merge.rawValue, "", "", merge),
      ("BOGUS", "", "", nil),
    ] as [(String, String, String, String?)] {
      try await outbox.enqueue(
        MessageControlOutboxRecord(
          kind: kind, conversationId: Self.chat, targetSenderDid: sender, targetWireId: wireId,
          recipientDid: Self.peer, queuedAt: Self.now, payload: payload))
    }

    #expect(try await repository.flush().sent == 6)

    let frames: [ControlOutboxKind: DIDCommType] = [
      .delete: .messageDelete, .edit: .messageEdit, .reaction: .reaction, .timer: .chatTimer,
      .confirm: .contactConfirm, .merge: .contactMerge,
    ]
    // The name and picture rows read the account and the group, so ControlOutboxProfileTests and
    // ControlOutboxAvatarTests send them; the group call rows ControlOutboxGroupCallTests, and the
    // device list and spare bundle rows ControlOutboxQuietTests
    #expect(
      Set(frames.keys).union([
        .profileName, .groupName, .profileAvatar, .groupAvatar, .pin, .gcallStart, .gcallEnd,
        .gcallRingKey, .devices, .spare,
      ]) == Set(ControlOutboxKind.allCases))
    let types = try wire.sent.map {
      try JSONObject(parsing: $0.envelope).optString("type", fallback: "")
    }
    let order: [ControlOutboxKind] = [.delete, .edit, .reaction, .timer, .confirm, .merge]
    #expect(types == order.map { frames[$0]?.rawValue })
    #expect(try await rows.map(\.kind) == ["BOGUS"])
  }

  @Test("an edit owed on a message that was deleted since is dropped without a send")
  func editOnADeletedMessage() async throws {
    try await store("m1", from: Self.ours)
    _ = try await repository.editMessage(messageId: "m1", text: "posle", linkPreview: nil)
    try await db.execute("UPDATE messages SET deleted_at = 5")

    #expect(try await repository.flush() == ControlFlushSummary(sent: 0, dropped: 1, owed: 0))
    #expect(wire.sent.isEmpty)
  }
}

extension ControlOutboxRepositoryImpl {
  /// An edit with no mentions, which is what these tests edit.
  fileprivate func editMessage(messageId: String, text: String, linkPreview: LinkPreview?)
    async throws -> EditOutcome
  {
    try await editMessage(
      messageId: messageId, text: text, linkPreview: linkPreview, mentions: [])
  }
}
