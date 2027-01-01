import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// `MessageDeletionRepositoryImpl` over a real database: nyx-android's
/// `MessageDeletionRepositoryImplTest`. A delete from a peer erases a message of its author in
/// place, once; a delete for me removes the row; a delete for everyone erases ours and owes the
/// recipients a frame, all or nothing.
@Suite(.timeLimit(.minutes(1)))
struct MessageDeletionRepositoryImplTests {
  private static let chat = "chat-1"
  private static let ours = "did:peer:2.EzOurs"
  private static let peer = "did:peer:2.EzPeer"
  private static let now: Int64 = 1_700_000_000_000

  private let db: TestDatabase
  private let clock = ManualClock(wallMillis: MessageDeletionRepositoryImplTests.now)
  private let effects = Effects()
  private let attachments = FakeOutgoingAttachments()
  private let repository: MessageDeletionRepositoryImpl

  init() async throws {
    db = try TestDatabase()
    let effects = effects
    repository = MessageDeletionRepositoryImpl(
      messageStore: db.messages, attachmentStore: db.attachments,
      conversationStore: db.conversations, groupMemberStore: db.groupMembers,
      outboxStore: MessageControlOutboxStore(database: db.database),
      outgoingAttachments: attachments,
      transaction: GRDBTransactionRunner(database: db.database), clock: clock,
      waitsForOwnDid: { _ in false }, deleteFiles: { effects.record(files: $0) },
      clearDecrypted: { effects.recordClear() },
      removePacked: { effects.record(packed: $0) },
      deleteBlobs: { effects.record(blobs: $0) },
      log: RecordingLogSink().log(.persistence))
    try await db.insert(
      conversationRecord(
        id: Self.chat,
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true, role: .owner),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ], timestamp: 1_000))
  }

  private func received(_ id: String, replyTo: String? = nil, replyQuote: String? = nil)
    -> MessageRecord
  {
    MessageRecord(
      id: id, wireId: "wire-\(id)", conversationId: Self.chat, senderId: Self.peer,
      content: "hi", timestamp: 1_000, status: "READ", type: "TEXT", replyToMessageId: replyTo,
      replyQuote: replyQuote)
  }

  private func own(_ id: String, status: String = "SENT") -> MessageRecord {
    MessageRecord(
      id: id, wireId: id, conversationId: Self.chat, senderId: Self.ours, content: "mine",
      timestamp: 2_000, status: status, type: "TEXT")
  }

  private func item(
    _ id: String, message: String, blobId: String? = nil, at: Int64 = 1_000
  ) -> AttachmentRecord {
    AttachmentRecord(
      id: id, messageId: message, conversationId: Self.chat, messageTimestamp: at, itemIndex: 0,
      kind: "IMAGE", mediaType: "image/jpeg", size: 10, paddedSize: 16,
      blobId: blobId, localFile: "file-\(id).bin", transferState: "DOWNLOADED")
  }

  private var owed: [MessageControlOutboxRecord] {
    get async throws { try await MessageControlOutboxStore(database: db.database).getAll() }
  }

  // MARK: A delete from a peer

  @Test("erases the message of its author in place, with its items, reactions and ops")
  func erasesInPlace() async throws {
    try await db.messages.insertNewMessage(received("r1"))
    try await db.attachments.insertAttachments([item("a1", message: "r1")])

    let result = try await repository.applyDelete(
      conversationId: Self.chat, authorDid: Self.peer, wireIds: ["wire-r1"])

    #expect(result == RemoteDeleteResult(erased: 1, tombstoned: 0))
    let row = try #require(try await db.messages.getMessageById("r1"))
    #expect(row.deletedAt == Self.now)
    #expect(row.content == "")
    #expect(row.status == "READ")
    #expect(row.senderId == Self.peer)
    #expect(row.timestamp == 1_000)
    #expect(try await db.attachments.getAttachmentsForMessage("r1").isEmpty)
    #expect(effects.files == ["file-a1.bin"])
    #expect(effects.clears == 1)
  }

  @Test("a delete from a peer makes the chat list read again, with one less unread")
  func erasedUnreadMessageLeavesTheList() async throws {
    var unread = received("r1")
    unread.status = "RECEIVED"
    try await db.messages.insertNewMessage(received("r0"))
    try await db.messages.insertNewMessage(unread)
    try await db.conversations.updateUnreadCount(conversationId: Self.chat, unreadCount: 1)
    var list = db.conversations.getVisibleConversations().makeAsyncIterator()
    #expect(try await list.next()?.first?.unreadCount == 1)

    _ = try await repository.applyDelete(
      conversationId: Self.chat, authorDid: Self.peer, wireIds: ["wire-r1"])

    #expect(try await list.next()?.first?.unreadCount == 0)
    #expect(try await db.messages.getLatestMessageForConversation(Self.chat)?.id == "r0")
  }

  @Test("a delete of everything from one author leaves ours and the other members' messages")
  func deleteAllFromTakesOnlyThatAuthor() async throws {
    let member = "did:peer:2.EzMember"
    try await db.messages.insertNewMessage(received("r1"))
    try await db.messages.insertNewMessage(received("r2"))
    try await db.messages.insertNewMessage(own("o1"))
    var other = received("r3")
    other.senderId = member
    other.wireSenderId = member
    try await db.messages.insertNewMessage(other)

    let result = try await repository.applyDeleteAllFrom(
      conversationId: Self.chat, authorDid: Self.peer)

    #expect(result == RemoteDeleteResult(erased: 2, tombstoned: 0))
    #expect(try await db.messages.getMessageById("r1")?.deletedAt == Self.now)
    #expect(try await db.messages.getMessageById("r2")?.deletedAt == Self.now)
    #expect(try await db.messages.getMessageById("o1")?.deletedAt == nil)
    #expect(try await db.messages.getMessageById("o1")?.content == "mine")
    #expect(try await db.messages.getMessageById("r3")?.deletedAt == nil)
    #expect(try await db.messages.getMessageById("r3")?.content == "hi")
  }

  private func mailboxRepository(
    ownLane: OSAllocatedUnfairLock<[String: [String]]>, waiting: Bool = false
  ) -> MessageDeletionRepositoryImpl {
    let effects = effects
    return MessageDeletionRepositoryImpl(
      messageStore: db.messages, attachmentStore: db.attachments,
      conversationStore: db.conversations, groupMemberStore: db.groupMembers,
      outboxStore: MessageControlOutboxStore(database: db.database),
      outgoingAttachments: attachments,
      transaction: GRDBTransactionRunner(database: db.database), clock: clock,
      waitsForOwnDid: { _ in waiting }, deleteFiles: { effects.record(files: $0) },
      clearDecrypted: { effects.recordClear() },
      removePacked: { effects.record(packed: $0) },
      deleteBlobs: { effects.record(blobs: $0) },
      accountOf: { waiting || $0 != Self.chat ? .main : .mailbox("mbx") },
      deleteMailboxBlobs: { did, blobs in ownLane.withLock { $0[did, default: []] += blobs } },
      log: RecordingLogSink().log(.persistence))
  }

  @Test("the blobs of a chat with a mailbox are asked of that mailbox, never of the main account")
  func mailboxBlobsStayOffTheMainLane() async throws {
    let ownLane = OSAllocatedUnfairLock(initialState: [String: [String]]())
    let repository = mailboxRepository(ownLane: ownLane)
    try await db.messages.insertNewMessage(own("o1"))
    try await db.messages.insertNewMessage(own("o2"))
    try await db.attachments.insertAttachments([
      item("a1", message: "o1", blobId: "blob-1"), item("a2", message: "o2", blobId: "blob-2"),
    ])
    let leftovers = try await repository.leftoversOf(conversationId: Self.chat)

    _ = try await repository.deleteForEveryone(conversationId: Self.chat, messageIds: ["o1"])

    #expect(ownLane.withLock { $0 } == ["mbx": ["blob-1"]])
    #expect(leftovers.ownLane)
    #expect(leftovers.mailbox == "mbx")
    // Read while the chat stood, and still said once nothing is left of it
    await repository.clearLeftovers(conversationId: "gone", leftovers: leftovers)
    #expect(ownLane.withLock { $0["mbx"] }?.sorted() == ["blob-1", "blob-1", "blob-2"])
    #expect(effects.blobs == [])
  }

  @Test("a chat that waits for a DID of this device asks no account to delete its blobs")
  func waitingChatAsksNoDelete() async throws {
    let ownLane = OSAllocatedUnfairLock(initialState: [String: [String]]())
    let repository = mailboxRepository(ownLane: ownLane, waiting: true)
    try await db.messages.insertNewMessage(own("o1"))
    try await db.attachments.insertAttachments([item("a1", message: "o1", blobId: "blob-1")])
    let leftovers = try await repository.leftoversOf(conversationId: Self.chat)

    _ = try await repository.deleteForEveryone(conversationId: Self.chat, messageIds: ["o1"])

    #expect(leftovers.blobIds == [])
    #expect(effects.blobs == [])
    #expect(ownLane.withLock { $0 } == [:])
  }

  /// The chat's move onto the mailbox `mbx`, answered at `at`.
  private func moveToMailbox(at: Int64) async throws -> MailboxStore {
    let mailboxes = MailboxStore(database: db.database)
    try await mailboxes.insert(MailboxRecord(did: "mbx", wakeKey: Data(count: 32)))
    try await mailboxes.bindRotation(did: "mbx", conversation: Self.chat, oldDid: Self.ours)
    try await mailboxes.confirmRotation(did: "mbx", closeOldAt: Int64.max, confirmedAt: at)
    return mailboxes
  }

  /// A sent photo, `blob` of message `message`, uploaded at `at`.
  private func photo(_ id: String, message: String, blob: String, at: Int64) async throws {
    try await db.messages.insertNewMessage(own(message))
    try await db.attachments.insertAttachments([
      item(id, message: message, blobId: blob, at: at)
    ])
  }

  /// A photo from before the chat moved onto its mailbox at 1 500, and one sent from the mailbox.
  private func photosAroundTheMove() async throws -> MailboxStore {
    try await photo("a1", message: "o1", blob: "blob-1", at: 1_000)
    let mailboxes = try await moveToMailbox(at: 1_500)
    try await photo("a2", message: "o2", blob: "blob-2", at: 2_000)
    return mailboxes
  }

  @Test("a mailbox is asked only for blobs uploaded after it took the chat over")
  func blobsFromBeforeTheMoveExpire() async throws {
    let ownLane = OSAllocatedUnfairLock(initialState: [String: [String]]())
    let repository = mailboxRepository(ownLane: ownLane)
    _ = try await photosAroundTheMove()

    let leftovers = try await repository.leftoversOf(conversationId: Self.chat)
    _ = try await repository.deleteForEveryone(
      conversationId: Self.chat, messageIds: ["o1", "o2"])

    #expect(leftovers.blobIds == ["blob-2"])
    #expect(ownLane.withLock { $0.values.flatMap(\.self) } == ["blob-2"])
    #expect(effects.blobs == [])
  }

  @Test("a move back that waits for its answer keeps the blobs from before the first move apart")
  func blobsFromBeforeAPendingMoveBack() async throws {
    let mailboxes = try await photosAroundTheMove()
    try await mailboxes.finishRotation(did: "mbx")
    try await mailboxes.bindMoveBack(did: "mbx", newDid: "did:main")

    let leftovers = try await repository.leftoversOf(conversationId: Self.chat)

    #expect(leftovers.blobIds == ["blob-2"])
  }

  @Test("back on the main account, nothing the mailbox uploaded is asked of it")
  func blobsOfTheMailboxAfterTheMoveBack() async throws {
    let mailboxes = MailboxStore(database: db.database)
    try await mailboxes.insert(MailboxRecord(did: "mbx", wakeKey: Data(count: 32)))
    try await mailboxes.bind(did: "mbx", conversation: Self.chat)
    try await photo("a1", message: "o1", blob: "blob-1", at: 1_000)
    try await photo("a2", message: "o2", blob: "blob-2", at: 2_000)
    try await mailboxes.bindMoveBack(did: "mbx", newDid: "did:main")
    try await mailboxes.confirmMoveBack(did: "mbx", closeOldAt: 9_000, confirmedAt: 3_000)

    let leftovers = try await repository.leftoversOf(conversationId: Self.chat)
    _ = try await repository.deleteForEveryone(
      conversationId: Self.chat, messageIds: ["o1", "o2"])

    #expect(leftovers.blobIds == [])
    #expect(effects.blobs == [])
  }

  @Test("deleted chats are stored, and what they owe queued, before a mailbox's blobs are asked")
  func chatsStoredBeforeTheirBlobs() async throws {
    let harness = try MessageHarness()
    let chats = ["first", "second"]
    for id in chats {
      try await harness.db.insert(
        conversationRecord(
          id: id, type: .direct, status: .active, name: id,
          participants: [
            participant("did:peer:2.EzPeer\(id)", "Peer", isCurrentUser: false),
            participant("did:peer:2.EzOurs\(id)", "Me", isCurrentUser: true),
          ], timestamp: 1_000))
      // A photo of ours in each, or there is nothing to ask and nothing to wait for
      try await harness.db.messages.insertNewMessage(
        MessageRecord(
          id: "m-\(id)", wireId: "m-\(id)", conversationId: id, senderId: "did:peer:2.EzOurs\(id)",
          content: "mine", timestamp: 2_000, status: "SENT", type: "TEXT"))
      try await harness.db.attachments.insertAttachments([
        AttachmentRecord(
          id: "a-\(id)", messageId: "m-\(id)", conversationId: id, messageTimestamp: 2_000,
          itemIndex: 0, kind: "IMAGE", mediaType: "image/jpeg", size: 10, paddedSize: 16,
          blobId: "blob-\(id)", localFile: "file-\(id).bin", transferState: "DOWNLOADED")
      ])
    }
    let asked = OSAllocatedUnfairLock(initialState: [String]())
    // A link that never comes up: the ask does not return
    let delete: @Sendable () -> DeleteConversationUseCase = {
      [db = harness.db, attachments, clock] in
      let deletion = MessageDeletionRepositoryImpl(
        messageStore: db.messages, attachmentStore: db.attachments,
        conversationStore: db.conversations, groupMemberStore: db.groupMembers,
        outboxStore: MessageControlOutboxStore(database: db.database),
        outgoingAttachments: attachments,
        transaction: GRDBTransactionRunner(database: db.database), clock: clock,
        waitsForOwnDid: { _ in false }, deleteFiles: { _ in }, clearDecrypted: {},
        removePacked: { _ in }, deleteBlobs: { _ in },
        accountOf: { .mailbox("mbx-\($0)") },
        deleteMailboxBlobs: { did, _ in
          asked.withLock { $0.append(did) }
          try? await Task.sleep(for: .seconds(60))
        }, log: RecordingLogSink().log(.persistence))
      return DeleteConversationUseCase(
        messageRepository: harness.repository, groupRepository: FakeGroupRepository(),
        whistleRepository: FakeWhistleRepository(), messageDeletion: deletion,
        flush: FlushControlOutboxUseCase(repository: FakeControlOutboxRepository()),
        setups: StubChatSetups())
    }

    let first = delete()
    let running = Task { try await first("first", forEveryone: true) }
    defer { running.cancel() }

    // The process ends here: what is stored is all that is left
    var queued = 0
    for _ in 0..<200 where queued == 0 {
      queued = try await harness.db.chatDeleteOutbox.getAll().count
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(queued == 1)
    #expect(try await harness.db.conversations.getConversationById("first") == nil)
    // The ask of the blobs is under way, and still nothing has answered it
    for _ in 0..<200 where asked.withLock(\.isEmpty) {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(asked.withLock { $0 } == ["mbx-first"])
    #expect(try await harness.db.conversations.getConversationById("second") != nil)

    // Started again, over the same database
    _ = try await delete()("second", forEveryone: true)
    #expect(try await harness.db.chatDeleteOutbox.getAll().count == 2)
    #expect(try await harness.db.conversations.getConversationById("second") == nil)
  }

  @Test("the blobs of a conversation to drop are ours, never the peer's")
  func ownBlobIdsExcludeThePeers() async throws {
    try await db.messages.insertNewMessage(received("r1"))
    try await db.messages.insertNewMessage(own("o1"))
    try await db.attachments.insertAttachments([
      item("a-theirs", message: "r1", blobId: "blob-theirs"),
      item("a-ours", message: "o1", blobId: "blob-ours"),
    ])

    let leftovers = try await repository.leftoversOf(conversationId: Self.chat)

    #expect(leftovers.blobIds == ["blob-ours"])
    #expect(try await db.messages.getOwnBlobIds(conversationId: Self.chat) == ["blob-ours"])
  }

  @Test("a replay, a message of another author and one of another chat change nothing")
  func onlyTheAuthorOnce() async throws {
    try await db.messages.insertNewMessage(received("r1"))
    try await db.messages.insertNewMessage(own("o1"))
    try await db.insert(
      conversationRecord(
        id: "other",
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true),
          participant("did:peer:2.EzOther", "Bo", isCurrentUser: false),
        ]))
    var elsewhere = received("r2")
    elsewhere.conversationId = "other"
    try await db.messages.insertNewMessage(elsewhere)
    _ = try await repository.applyDelete(
      conversationId: Self.chat, authorDid: Self.peer, wireIds: ["wire-r1"])
    clock.advance(by: .seconds(60))

    // the peer names its own message again, our message by its id, and a message of another chat
    let result = try await repository.applyDelete(
      conversationId: Self.chat, authorDid: Self.peer, wireIds: ["wire-r1", "wire-r2"])

    #expect(result == RemoteDeleteResult(erased: 0, tombstoned: 0))
    #expect(try await db.messages.getMessageById("r1")?.deletedAt == Self.now)
    #expect(try await db.messages.getMessageById("r2")?.deletedAt == nil)
    let wrongAuthor = try await repository.applyDelete(
      conversationId: Self.chat, authorDid: Self.peer, wireIds: ["o1"])
    #expect(wrongAuthor == RemoteDeleteResult(erased: 0, tombstoned: 1))
    #expect(try await db.messages.getMessageById("o1")?.deletedAt == nil)
  }

  @Test("an id that is not stored leaves a tombstone, so the message is not stored when it comes")
  func tombstonesAnUnknownId() async throws {
    let result = try await repository.applyDelete(
      conversationId: Self.chat, authorDid: Self.peer, wireIds: ["late"])

    #expect(result == RemoteDeleteResult(erased: 0, tombstoned: 1))
    #expect(try await db.messages.isTombstoned(senderDid: Self.peer, wireId: "late", now: Self.now))
  }

  @Test("the quotes of an erased message lose their snippet and stay")
  func quotesLoseTheirSnippet() async throws {
    try await db.messages.insertNewMessage(received("r1"))
    let quote = ReplyToCodec.encode(
      ReplyTo(id: "wire-r1", senderId: Self.peer, kind: .text, text: "secret"))
    var reply = own("reply")
    reply.replyToMessageId = "wire-r1"
    reply.replyQuote = quote
    try await db.messages.insertNewMessage(reply)

    _ = try await repository.applyDelete(
      conversationId: Self.chat, authorDid: Self.peer, wireIds: ["wire-r1"])

    let decoded = ReplyToCodec.decode(try await db.messages.getMessageById("reply")?.replyQuote)
    #expect(decoded?.id == "wire-r1")
    #expect(decoded?.text == nil)
  }

  @Test("a system line is not deleted by a peer")
  func systemLineStays() async throws {
    var line = received("s1")
    line.type = "SYSTEM"
    try await db.messages.insertNewMessage(line)

    _ = try await repository.applyDelete(
      conversationId: Self.chat, authorDid: Self.peer, wireIds: ["wire-s1"])

    #expect(try await db.messages.getMessageById("s1")?.deletedAt == nil)
  }

  // MARK: Delete for me

  @Test("removes the rows, leaves a tombstone for a received one, and owes the peers what it did")
  func deleteForMe() async throws {
    try await db.messages.insertNewMessage(received("r1"))
    try await db.messages.insertNewMessage(own("o1"))
    try await db.attachments.insertAttachments([item("a1", message: "r1")])
    _ = try await repository.deleteForEveryone(conversationId: Self.chat, messageIds: ["o1"])

    let result = try await repository.deleteForMe(
      conversationId: Self.chat, messageIds: ["r1", "o1", "r1"])

    #expect(result == DeleteForMeResult(removed: 2, kept: 0))
    #expect(try await db.messages.getMessageById("r1") == nil)
    #expect(try await db.messages.getMessageById("o1") == nil)
    #expect(
      try await db.messages.isTombstoned(senderDid: Self.peer, wireId: "wire-r1", now: Self.now))
    #expect(try await !db.messages.isTombstoned(senderDid: Self.ours, wireId: "o1", now: Self.now))
    #expect(try await owed.map(\.targetWireId) == ["o1"])
    #expect(effects.files == ["file-a1.bin"])
    #expect(effects.packed.contains("r1"))
  }

  @Test(
    "keeps a message whose whistle blob is still owed a delete, and never removes a system line")
  func keepsWhatCannotGo() async throws {
    var line = received("s1")
    line.type = "SYSTEM"
    try await db.messages.insertNewMessage(line)
    try await db.messages.insertNewMessage(received("r1"))
    var indebted = item("a1", message: "r1")
    indebted.peerDeleteState = "PENDING"
    try await db.attachments.insertAttachments([indebted])

    let result = try await repository.deleteForMe(
      conversationId: Self.chat, messageIds: ["s1", "r1"])

    #expect(result == DeleteForMeResult(removed: 0, kept: 1))
    #expect(try await db.messages.getMessageById("s1") != nil)
    #expect(try await db.messages.getMessageById("r1") != nil)
  }

  // MARK: Delete for everyone

  @Test("erases our messages in place and owes the peer one delete per message")
  func deleteForEveryone() async throws {
    try await db.messages.insertNewMessage(own("o1"))
    try await db.messages.insertNewMessage(own("o2"))
    try await db.attachments.insertAttachments([item("a1", message: "o1", blobId: "blob-1")])

    let deleted = try await repository.deleteForEveryone(
      conversationId: Self.chat, messageIds: ["o1", "o2"])

    #expect(deleted == 2)
    #expect(try await db.messages.getMessageById("o1")?.deletedAt == Self.now)
    #expect(try await db.messages.getMessageById("o2")?.status == "SENT")
    let rows = try await owed
    #expect(rows.map(\.kind) == ["DELETE", "DELETE"])
    #expect(Set(rows.map(\.targetWireId)) == ["o1", "o2"])
    #expect(Set(rows.map(\.recipientDid)) == [Self.peer])
    #expect(effects.blobs == ["blob-1"])
    #expect(effects.packed == ["o1", "o2"])
  }

  @Test("does nothing, and says so, unless every id is ours to delete in an open chat")
  func allOrNothing() async throws {
    try await db.messages.insertNewMessage(own("o1"))
    try await db.messages.insertNewMessage(received("r1"))
    var system = own("s1")
    system.type = "SYSTEM"
    try await db.messages.insertNewMessage(system)
    var foreign = own("foreign")
    foreign.senderId = "did:peer:2.EzOldDid"
    foreign.wireSenderId = "did:peer:2.EzOldDid"
    try await db.messages.insertNewMessage(foreign)
    _ = try await repository.deleteForEveryone(conversationId: Self.chat, messageIds: ["o1"])
    try await db.messages.insertNewMessage(own("o3"))

    for ids in [
      ["o3", "r1"], ["o3", "s1"], ["o3", "foreign"], ["o3", "o1"], ["o3", "missing"], [],
    ] {
      #expect(
        try await repository.deleteForEveryone(conversationId: Self.chat, messageIds: ids) == 0,
        "\(ids)")
    }
    try await db.execute("UPDATE conversations SET status = 'CLOSED'")
    #expect(
      try await repository.deleteForEveryone(conversationId: Self.chat, messageIds: ["o3"]) == 0)

    #expect(try await db.messages.getMessageById("o3")?.deletedAt == nil)
    #expect(try await owed.count == 1)
  }

  @Test("a whistle thread is never asked to delete")
  func whistleThread() async throws {
    try await db.messages.insertNewMessage(own("o1"))
    try await db.execute("UPDATE conversations SET type = 'WHISTLE'")

    #expect(
      try await repository.deleteForEveryone(conversationId: Self.chat, messageIds: ["o1"]) == 0)
  }

  @Test("a message still waiting for its time is cancelled and nobody is told")
  func scheduledIsCancelled() async throws {
    var waiting = own("o1", status: "SCHEDULED")
    waiting.scheduledAt = Self.now + 60_000
    try await db.messages.insertNewMessage(waiting)

    let deleted = try await repository.deleteForEveryone(
      conversationId: Self.chat, messageIds: ["o1"])

    #expect(deleted == 1)
    #expect(try await db.messages.getMessageById("o1") == nil)
    #expect(try await owed.isEmpty)
  }

  @Test(
    "a message still being sent is cancelled with its uploads, and the peer is still owed the delete"
  )
  func sendingIsCancelledButOwed() async throws {
    try await db.messages.insertNewMessage(own("o1", status: "SENDING"))
    attachments.stub { stubs in
      stubs.hasItems = { $0 == "o1" }
      stubs.cancel = { $0 == "o1" }
    }

    let deleted = try await repository.deleteForEveryone(
      conversationId: Self.chat, messageIds: ["o1"])

    #expect(deleted == 1)
    #expect(attachments.calls.contains(.cancel("o1")))
    #expect(try await owed.map(\.targetWireId) == ["o1"])
  }

  @Test("a group owes the members the message was sent to who are still members")
  func groupRecipients() async throws {
    let group = "group-1"
    let member = "did:peer:2.EzMember"
    let left = "did:peer:2.EzLeft"
    let late = "did:peer:2.EzLate"
    try await db.insert(
      conversationRecord(
        id: group, type: .group,
        participants: [participant("did:peer:2.EzOurGroup", "Me", isCurrentUser: true)]))
    for (did, isSelf, leftAt) in [
      ("did:peer:2.EzOurGroup", true, nil), (member, false, nil), (left, false, Int64(5)),
      (late, false, nil),
    ] {
      _ = try await db.groupMembers.insertMember(
        GroupMemberRecord(
          groupId: group, groupDid: did, displayName: did, isSelf: isSelf, addedAt: 1,
          leftAt: leftAt))
    }
    var message = own("g1")
    message.conversationId = group
    message.senderId = "did:peer:2.EzOurGroup"
    message.wireSenderId = "did:peer:2.EzOurGroup"
    try await db.messages.insertNewMessage(message)
    try await db.messages.insertRecipients(
      [member, left].map {
        MessageRecipientRecord(messageId: "g1", recipientDid: $0, status: "SENT", updatedAt: 1)
      })

    let deleted = try await repository.deleteForEveryone(
      conversationId: group, messageIds: ["g1"])

    #expect(deleted == 1)
    #expect(try await owed.map(\.recipientDid) == [member])
  }
}

/// What the clean-up after a commit was asked to do.
private final class Effects: Sendable {
  private struct State: Sendable {
    var files: [String] = []
    var clears = 0
    var packed: [String] = []
    var blobs: [String] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var files: [String] { state.withLock { $0.files } }
  var clears: Int { state.withLock { $0.clears } }
  var packed: [String] { state.withLock { $0.packed } }
  var blobs: [String] { state.withLock { $0.blobs } }

  func record(files: [String]) { state.withLock { $0.files += files } }
  func recordClear() { state.withLock { $0.clears += 1 } }
  func record(packed id: String) { state.withLock { $0.packed.append(id) } }
  func record(blobs: [String]) { state.withLock { $0.blobs += blobs } }
}
