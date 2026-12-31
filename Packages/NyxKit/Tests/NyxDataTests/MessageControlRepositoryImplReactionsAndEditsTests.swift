import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import Testing

@testable import NyxData
@testable import NyxPersistence

/// `applyReaction` and `applyEdit` of `MessageControlRepositoryImpl` over a real database:
/// nyx-android's `MessageControlRepositoryImplReactionsAndEditsTest`. The newest counter wins, a
/// frame that outruns its message waits for it, and a deleted message takes neither.
@Suite(.timeLimit(.minutes(1)))
struct MessageControlRepositoryImplReactionsAndEditsTests {
  private static let chat = "c1"
  private static let ours = "did:peer:2.EzOurs"
  private static let peer = "did:peer:2.EzPeer"
  private static let third = "did:peer:2.EzThird"

  private let harness: MessageHarness
  private let repository: MessageControlRepositoryImpl

  init() async throws {
    let harness = try MessageHarness()
    self.harness = harness
    repository = MessageControlRepositoryImpl(
      messageStore: harness.db.messages, conversationStore: harness.db.conversations,
      groupPendingFrameStore: GroupPendingFrameStore(database: harness.db.database),
      contactStore: harness.db.contacts, groupMemberStore: harness.db.groupMembers,
      transaction: GRDBTransactionRunner(database: harness.db.database), clock: harness.wallClock)
    try await harness.db.insert(
      conversationRecord(
        id: Self.chat,
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true, role: .owner),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ], timestamp: 1_000),
      conversationRecord(
        id: "c2", participants: [participant(Self.third, "Ivo", isCurrentUser: false)]))
  }

  private var store: MessageStore { harness.db.messages }

  private func react(
    _ id: String, _ emoji: String?, at: Int64, from reactor: String = peer, target: String = peer,
    in conversation: String = chat
  ) async throws -> ControlOutcome {
    try await repository.applyReaction(
      conversationId: conversation, reactorDid: reactor,
      body: ReactionBody(targetId: id, targetSender: target, emoji: emoji, at: at),
      payload: Self.payload(id: id, from: target, emoji: emoji, at: at))
  }

  private func edit(_ id: String, _ text: String, at: Int64, from author: String = peer)
    async throws -> ControlOutcome
  {
    try await repository.applyEdit(
      conversationId: Self.chat, authorDid: author,
      body: MessageEditBody(id: id, at: at, text: text),
      payload: #"{"id":"\#(id)","at":\#(at),"text":"\#(text)"}"#)
  }

  private static func payload(id: String, from: String, emoji: String?, at: Int64) -> String {
    #"{"id":"\#(id)","from":"\#(from)","emoji":"\#(emoji ?? "")","at":\#(at)}"#
  }

  private func emoji(of id: String, by reactor: String = peer) async throws -> String?? {
    try await store.getReaction(messageId: id, reactorDid: reactor).map(\.emoji)
  }

  private func givenMessage(_ id: String, from sender: String = peer) async throws {
    try await harness.db.store(
      message(id, in: Self.chat, from: sender, content: "pre", status: .delivered))
  }

  private var parked: Int {
    get async throws {
      try await store.countPendingOps(conversationId: Self.chat, actorDid: Self.peer)
    }
  }

  // MARK: Reactions

  @Test("a reaction is stored under its reactor, and one with an older or equal counter is not")
  func newestCounterWins() async throws {
    try await givenMessage("m1")

    #expect(try await react("m1", "👍", at: 10) == .applied)
    #expect(try await react("m1", "❤️", at: 10) == .ignored)
    #expect(try await react("m1", "❤️", at: 9) == .ignored)
    #expect(try await emoji(of: "m1") == "👍")
    #expect(try await react("m1", "❤️", at: 11) == .applied)
    #expect(try await emoji(of: "m1") == "❤️")
  }

  @Test("a removal keeps the row with no emoji, so an older add cannot bring the reaction back")
  func removalKeepsTheRow() async throws {
    try await givenMessage("m1")
    _ = try await react("m1", "👍", at: 10)

    #expect(try await react("m1", nil, at: 12) == .applied)
    #expect(try await react("m1", "👍", at: 11) == .ignored)

    #expect(try await emoji(of: "m1") == .some(nil))
  }

  @Test("each reactor holds a reaction of their own on the message")
  func onePerReactor() async throws {
    try await givenMessage("m1", from: Self.ours)

    _ = try await react("m1", "👍", at: 5, from: Self.peer, target: Self.ours)
    _ = try await react("m1", "😂", at: 5, from: Self.third, target: Self.ours)

    #expect(try await emoji(of: "m1", by: Self.peer) == "👍")
    #expect(try await emoji(of: "m1", by: Self.third) == "😂")
  }

  @Test("a reaction on a deleted message, a line, or a message of another chat changes nothing")
  func reactionIgnored() async throws {
    try await givenMessage("deleted")
    try await store.markErased(messageId: "deleted", deletedAt: 5)
    try await harness.db.store(
      Message(
        id: "line", conversationId: Self.chat, senderId: Self.peer, content: "x", timestamp: 1,
        status: .delivered, type: .system))
    try await givenMessage("other")

    #expect(try await react("deleted", "👍", at: 10) == .ignored)
    #expect(try await react("line", "👍", at: 10) == .ignored)
    #expect(try await react("other", "👍", at: 10, in: "c2") == .ignored)

    for id in ["deleted", "line", "other"] {
      #expect(try await emoji(of: id) == nil, "\(id)")
    }
  }

  // MARK: Parked

  @Test("what waits for a message that was filed and not received is applied on demand")
  func appliesWhatWaitsForAFiledMessage() async throws {
    #expect(try await react("m1", "👍", at: 10) == .parked)
    try await givenMessage("m1")
    #expect(try await emoji(of: "m1") == nil)

    try await repository.applyParked()

    #expect(try await emoji(of: "m1") == "👍")
    #expect(try await parked == 0)
    #expect(try await store.getMessagesWithPendingOps().isEmpty)
  }

  @Test("a reaction that outruns its message waits, and lands in the transaction that stores it")
  func reactionWaitsForItsMessage() async throws {
    #expect(try await react("m1", "👍", at: 10) == .parked)
    #expect(try await parked == 1)

    try await harness.repository.saveIncomingMessage(
      message("m1", in: Self.chat, from: Self.peer, status: .delivered))

    #expect(try await emoji(of: "m1") == "👍")
    #expect(try await parked == 0)
  }

  @Test("an edit that outruns its message waits, and lands in the transaction that stores it")
  func editWaitsForItsMessage() async throws {
    #expect(try await edit("m1", "posle", at: 10) == .parked)

    try await harness.repository.saveIncomingMessage(
      message("m1", in: Self.chat, from: Self.peer, content: "pre", status: .delivered))

    let row = try #require(try await store.getMessageById("m1"))
    #expect(row.content == "posle" && row.editedAt == 10)
    #expect(try await parked == 0)
  }

  @Test("a frame waits once, at its newest counter")
  func parkedAtTheNewestCounter() async throws {
    _ = try await react("m1", "👍", at: 10)
    _ = try await react("m1", "❤️", at: 12)
    _ = try await react("m1", "😂", at: 11)

    #expect(try await parked == 1)
    try await harness.repository.saveIncomingMessage(
      message("m1", in: Self.chat, from: Self.peer, status: .delivered))
    #expect(try await emoji(of: "m1") == "❤️")
  }

  @Test("a frame for a message that was deleted is not parked")
  func tombstoneGates() async throws {
    try await store.insertTombstone(
      MessageTombstoneRecord(
        senderDid: Self.peer, messageId: "m1", conversationId: Self.chat,
        createdAt: harness.wallClock.currentTimeMillis,
        purgeAt: harness.wallClock.currentTimeMillis + 1_000))

    #expect(try await react("m1", "👍", at: 10) == .ignored)
    #expect(try await edit("m1", "posle", at: 10) == .ignored)
    #expect(try await parked == 0)
  }

  @Test("an actor holds 200 parked frames per chat, the oldest arrival dropped first")
  func parkedCap() async throws {
    for index in 0..<201 {
      harness.wallClock.advance(by: .milliseconds(1))
      _ = try await react("m\(index)", "👍", at: 1)
    }

    #expect(try await parked == 200)
    #expect(
      try await store.pendingOpAt(
        targetSenderDid: Self.peer, targetWireId: "m0", kind: "REACTION", actorDid: Self.peer)
        == nil)
  }

  @Test("a frame whose body is over 64 KiB is dropped, and one older than 31 days is swept")
  func parkedLimits() async throws {
    let big = String(repeating: "a", count: MessageControlOps.parkedMaxPayloadBytes + 1)
    let outcome = try await repository.applyEdit(
      conversationId: Self.chat, authorDid: Self.peer,
      body: MessageEditBody(id: "m1", at: 1, text: "x"), payload: big)
    #expect(outcome == .ignored)

    _ = try await react("m2", "👍", at: 1)
    harness.wallClock.advance(by: .seconds(31 * 24 * 60 * 60 + 1))
    _ = try await repository.pruneExpired()

    #expect(try await parked == 0)
  }

  @Test("a parked frame filed under another chat than its message's is dropped unapplied")
  func parkedForAnotherChat() async throws {
    _ = try await react("m1", "👍", at: 10, in: "c2")

    try await harness.repository.saveIncomingMessage(
      message("m1", in: Self.chat, from: Self.peer, status: .delivered))

    #expect(try await emoji(of: "m1") == nil)
    #expect(try await store.countPendingOps(conversationId: "c2", actorDid: Self.peer) == 0)
  }

  @Test(
    "deleting our message drops the reactions on it and what is owed for it, and shuts it to frames"
  )
  func deleteShutsTheMessage() async throws {
    try await givenMessage("m1", from: Self.ours)
    _ = try await react("m1", "👍", at: 10, target: Self.ours)
    try await MessageControlOutboxStore(database: harness.db.database).enqueue(
      MessageControlOutboxRecord(
        kind: "REACTION", conversationId: Self.chat, targetSenderDid: Self.ours,
        targetWireId: "m1", recipientDid: Self.peer, queuedAt: 1))

    try await harness.repository.deleteMessage(messageId: "m1")

    let row = try #require(try await store.getMessageById("m1"))
    #expect(row.content.isEmpty && row.deletedAt != nil)
    #expect(try await emoji(of: "m1") == nil)
    #expect(try await MessageControlOutboxStore(database: harness.db.database).getAll().isEmpty)
    #expect(try await react("m1", "❤️", at: 20, target: Self.ours) == .ignored)
  }

  @Test("the reactions of a chat reach the domain without the removals")
  func observedReactions() async throws {
    try await givenMessage("m1")
    _ = try await react("m1", "👍", at: 10)
    _ = try await react("m1", nil, at: 11, from: Self.third)
    var iterator = MessageReactionRepositoryImpl(messageStore: store)
      .observeReactions(conversationId: Self.chat).makeAsyncIterator()

    let reactions = try #require(try await iterator.next())

    #expect(
      reactions == [MessageReaction(messageId: "m1", reactorDid: Self.peer, emoji: "👍", at: 10)])
  }

  // MARK: Edits

  @Test("an edit changes the text and the counter alone, and an older one changes nothing")
  func editWins() async throws {
    try await givenMessage("m1")
    let before = try #require(try await store.getMessageById("m1"))

    #expect(try await edit("m1", "posle", at: 10) == .applied)
    #expect(try await edit("m1", "ranije", at: 9) == .ignored)
    #expect(try await edit("m1", "posle", at: 10) == .ignored)

    var expected = before
    expected.content = "posle"
    expected.editedAt = 10
    #expect(try await store.getMessageById("m1") == expected)
  }

  @Test("an edit rewrites the snippet of the quotes of the message")
  func editRewritesQuotes() async throws {
    try await givenMessage("m1")
    var reply = message("r1", in: Self.chat, from: Self.ours, content: "ok", status: .sent)
    reply.replyTo = ReplyTo(id: "m1", senderId: Self.peer, kind: .text, text: "pre")
    try await harness.db.store(reply)

    _ = try await edit("m1", "posle", at: 10)

    let quote = ReplyToCodec.decode(try await store.getMessageById("r1")?.replyQuote)
    #expect(quote?.text == "posle")
  }

  @Test("an edit that is not by the sender of the message never reaches it")
  func editByAStranger() async throws {
    try await givenMessage("m1")

    #expect(try await edit("m1", "posle", at: 10, from: Self.third) == .parked)

    #expect(try await store.getMessageById("m1")?.content == "pre")
  }

  @Test(
    "an edit of a deleted or view-once message, or a caption past its limit, changes nothing",
    arguments: [
      ("UPDATE messages SET deleted_at = 5", "posle"),
      ("UPDATE messages SET view_once = 1", "posle"),
      (
        "UPDATE messages SET type = 'IMAGE'",
        String(repeating: "a", count: AppConstants.Validation.maxMessageLength + 1)
      ),
    ])
  func editIgnored(setup: String, text: String) async throws {
    try await givenMessage("m1")
    try await harness.db.execute(setup)

    #expect(try await edit("m1", text, at: 10) == .ignored)

    #expect(try await store.getMessageById("m1")?.editedAt == nil)
  }
}
