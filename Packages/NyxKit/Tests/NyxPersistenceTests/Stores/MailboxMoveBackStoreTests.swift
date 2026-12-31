import Foundation
import NyxDomain
import Testing

@testable import NyxPersistence

/// The queries of the mailboxes that treat a mailbox its chat moved back from as it is: it serves
/// nothing, and it still wakes and is dialled until it is closed.
@Suite(.timeLimit(.minutes(1)))
struct MailboxMoveBackStoreTests {
  static let box = "did:peer:2.EzBox"
  static let main = "did:peer:2.EzMain"
  static let peer = "did:peer:2.EzPeer"

  private let storage: StoreDatabase

  init() async throws {
    storage = try StoreDatabase()
    try await storage.conversations.insertConversation(chat("chat-1", ours: Self.box))
    try await store.insert(
      MailboxRecord(
        did: Self.box, conversation: "chat-1", wakeKey: Data(repeating: 2, count: 32),
        state: .active))
  }

  private var store: MailboxStore { MailboxStore(database: storage.database) }

  private func chat(_ id: String, ours: String, hidden: Bool = false) -> ConversationRecord {
    let participants = [
      Participant(
        userId: ours, displayName: "", avatarUrl: nil, role: .member, joinedAt: 0,
        isCurrentUser: true),
      Participant(
        userId: Self.peer, displayName: "Ana", avatarUrl: nil, role: .member, joinedAt: 0,
        isCurrentUser: false),
    ]
    return ConversationRecord(
      id: id, displayName: "Ana",
      participants: ConversationMapper.serializeParticipants(participants),
      timestamp: 1_000, type: "DIRECT", isHidden: hidden)
  }

  private func first<Value: Sendable>(_ stream: AsyncThrowingStream<Value, any Error>) async throws
    -> Value?
  {
    for try await value in stream { return value }
    return nil
  }

  private func moveBack(answered: Bool) async throws {
    try await store.bindMoveBack(did: Self.box, newDid: Self.main)
    try await store.recordRebindSent(did: Self.box, at: 10)
    if answered { try await store.confirmMoveBack(did: Self.box, closeOldAt: 500, confirmedAt: 20) }
  }

  /// A photo of `message` whose upload has a target of the account the chat runs on; `uploaded`
  /// when it is through.
  private func photo(_ message: String, in chat: String, uploaded: Bool = false) async throws {
    try await storage.database.write { db in
      try db.execute(
        sql: """
          INSERT INTO messages (id, wire_id, conversation_id, sender_id, content, timestamp, \
          status, type, wire_sender_id) VALUES (:id, :id, :chat, 's', '', 100, 'SENDING', \
          'TEXT', 's')
          """, arguments: ["id": message, "chat": chat])
    }
    var item = AttachmentRecord(
      id: message, messageId: message, conversationId: chat, messageTimestamp: 100,
      itemIndex: 0, kind: "IMAGE", mediaType: "image/jpeg", size: 10, paddedSize: 16,
      blobId: "blob-\(message)", transferState: uploaded ? "UPLOADED" : "UPLOADING")
    item.uploadUrl = uploaded ? nil : "target"
    item.uploadedAt = uploaded ? 100 : nil
    item.transferredBytes = 8
    try await AttachmentStore(database: storage.database).insertAttachments([item])
  }

  /// The upload of the item `id`: its blob, target, persisted bytes and state.
  private func upload(_ id: String) async throws -> [String?] {
    let item = try #require(
      try await storage.database.read { db in
        try AttachmentRecord.fetchOne(
          db, sql: "SELECT * FROM attachments WHERE id = :id", arguments: ["id": id])
      })
    return [item.blobId, item.uploadUrl, String(item.transferredBytes), item.transferState]
  }

  @Test(
    "an unfinished upload is begun again once the chat runs on another account",
    arguments: [true, false])
  func unfinishedUploadsAreForgotten(isBack: Bool) async throws {
    let chat = isBack ? "chat-1" : "chat-2"
    let fresh = "did:peer:2.EzFresh"
    if !isBack {
      // The other chat moves onto a mailbox: it speaks from its old DID until the answer
      try await storage.conversations.insertConversation(self.chat(chat, ours: fresh))
      try await store.insert(MailboxRecord(did: fresh, wakeKey: Data(repeating: 3, count: 32)))
      try await store.bindRotation(did: fresh, conversation: chat, oldDid: Self.main)
    }
    try await photo("half", in: chat)
    try await photo("done", in: chat, uploaded: true)

    if isBack {
      try await moveBack(answered: true)
    } else {
      try await store.confirmRotation(did: fresh, closeOldAt: 500, confirmedAt: 200)
    }

    #expect(try await upload("half") == [nil, nil, "0", "ENCRYPTED"])
    #expect(try await upload("done") == ["blob-done", nil, "8", "UPLOADED"])
  }

  @Test(
    "a mailbox the chat moved back from serves nothing, and is still woken and dialled until it is closed"
  )
  func leavingMailboxServesNothing() async throws {
    #expect(try await store.get(conversation: "chat-1")?.did == Self.box)
    #expect(try await store.runsOnMailbox(conversation: "chat-1"))
    #expect(try await first(store.observeCallPeer(did: Self.box)) == Self.peer)
    #expect(try await first(store.observeConversationIds()) == ["chat-1"])
    #expect(try await first(store.observeProgress())?.moved == 1)

    try await moveBack(answered: true)

    #expect(try await store.get(conversation: "chat-1") == nil)
    #expect(try await store.runsOnMailbox(conversation: "chat-1") == false)
    #expect(try await first(store.observeCallPeer(did: Self.box)) == .some(nil))
    #expect(try await first(store.observeConversationIds()) == [])
    #expect(try await first(store.observeProgress())?.moved == 0)
    #expect(try await first(store.observeWakeKeys())?.count == 1)
    #expect(try await store.dialableDids() == [Self.box])
  }

  @Test("a move back that waits for its answer keeps the chat on the mailbox")
  func unansweredMoveBackKeepsTheChat() async throws {
    try await moveBack(answered: false)

    #expect(try await store.get(conversation: "chat-1")?.did == Self.box)
    #expect(try await store.runsOnMailbox(conversation: "chat-1"))
    #expect(try await first(store.observeProgress())?.moved == 1)
  }

  @Test("the main socket stays up for the new DID of a move back until it is answered")
  func mainSocketWaitsForTheAnswer() async throws {
    #expect(try await store.rotatingOldDids().isEmpty)
    let before = try #require(try await first(store.observeSocketDemand()))

    try await moveBack(answered: false)
    #expect(try await store.rotatingOldDids() == [Self.main])
    let during = try #require(try await first(store.observeSocketDemand()))
    #expect(during != before)

    try await store.confirmMoveBack(did: Self.box, closeOldAt: 500, confirmedAt: 20)
    #expect(try await store.rotatingOldDids().isEmpty)
  }

  @Test("the progress counts the chats that wait for the answer to their move back")
  func progressCountsMovesBackWaiting() async throws {
    try await storage.conversations.insertConversation(chat("chat-2", ours: "did:peer:2.EzBox2"))
    try await store.insert(
      MailboxRecord(
        did: "did:peer:2.EzBox2", conversation: "chat-2", wakeKey: Data(repeating: 3, count: 32),
        state: .active))
    try await moveBack(answered: false)

    let progress = try #require(try await first(store.observeProgress()))
    #expect(progress.total == 2 && progress.moved == 2 && progress.waitingBack == 1)
    #expect(progress.waiting == 0)
  }

  @Test("a chat whose contact did not follow counts where it is left, and waits no more")
  func quietChatsAreCountedByDirection() async throws {
    try await storage.conversations.insertConversation(chat("chat-2", ours: "did:peer:2.EzOur2"))
    try await moveBack(answered: false)
    for conversation in ["chat-1", "chat-2", "deleted"] {
      try await store.setQuietMove(conversation: conversation, true)
    }

    let marked = try #require(try await first(store.observeProgress()))
    #expect(marked.quiet == 1 && marked.quietBack == 1 && marked.waitingBack == 0)

    try await store.setQuietMove(conversation: "chat-1", false)
    let cleared = try #require(try await first(store.observeProgress()))
    #expect(cleared.quiet == 1 && cleared.quietBack == 0 && cleared.waitingBack == 1)
  }

  @Test("a hidden chat is in no count of the move back")
  func hiddenChatIsNotCounted() async throws {
    try await storage.conversations.insertConversation(
      chat("hidden", ours: "did:peer:2.EzBoxHidden", hidden: true))
    try await store.insert(
      MailboxRecord(
        did: "did:peer:2.EzBoxHidden", conversation: "hidden",
        wakeKey: Data(repeating: 4, count: 32), state: .active))
    try await store.bindMoveBack(did: "did:peer:2.EzBoxHidden", newDid: "did:peer:2.EzMainHidden")
    try await store.recordRebindSent(did: "did:peer:2.EzBoxHidden", at: 10)

    let progress = try #require(try await first(store.observeProgress()))
    #expect(progress.total == 1 && progress.moved == 1 && progress.waitingBack == 0)
  }

  @Test("the move back is shown below Maximum while a chat is on a mailbox, and not when none is")
  func shownWhileAChatIsOnAMailbox() {
    let onMailbox = MailboxMigrationProgress(moved: 1, total: 2, waitingBack: 1)
    #expect(
      onMailbox.shown(atMaximum: false)
        == MailboxMigrationProgress(moved: 1, total: 2, waiting: 1, back: true))
    #expect(MailboxMigrationProgress(moved: 0, total: 2).shown(atMaximum: false) == nil)
    #expect(MailboxMigrationProgress(moved: 0, total: 0).shown(atMaximum: false) == nil)
    #expect(onMailbox.shown(atMaximum: true)?.back == false)
  }
}

/// A ring to the new DID of our own move that the contact has not been answered yet is for the chat
/// as it stands.
@Suite(.timeLimit(.minutes(1)))
struct CallPeerOfAMoveTests {
  static let ours = "did:peer:2.EzOurs"
  static let newDid = "did:peer:2.EzNew"
  static let peer = "did:peer:2.EzPeer"

  private let storage: StoreDatabase

  init() async throws {
    storage = try StoreDatabase()
    let participants = [
      Participant(
        userId: Self.ours, displayName: "", avatarUrl: nil, role: .member, joinedAt: 0,
        isCurrentUser: true),
      Participant(
        userId: Self.peer, displayName: "Ana", avatarUrl: nil, role: .member, joinedAt: 0,
        isCurrentUser: false),
    ]
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: "chat-1", displayName: "Ana",
        participants: ConversationMapper.serializeParticipants(participants), timestamp: 1_000,
        type: "DIRECT"))
  }

  private var mailboxes: MailboxStore { MailboxStore(database: storage.database) }

  @Test("a ring to the new DID of a move back that waits is for the chat, with that DID as ours")
  func moveBackBeforeTheAnswer() async throws {
    try await mailboxes.insert(
      MailboxRecord(
        did: Self.ours, conversation: "chat-1", wakeKey: Data(repeating: 2, count: 32),
        state: .active))
    #expect(try await storage.calls.peer(from: Self.peer, to: Self.newDid) == nil)

    try await mailboxes.bindMoveBack(did: Self.ours, newDid: Self.newDid)

    let peer = try #require(try await storage.calls.peer(from: Self.peer, to: Self.newDid))
    #expect(peer.conversationID == "chat-1" && peer.ourDid == Self.newDid)
    #expect(try await storage.calls.peer(from: Self.peer, to: Self.ours)?.ourDid == Self.ours)
  }

  @Test("a ring to the new mailbox of a move onto a mailbox that waits is for the chat too")
  func forwardBeforeTheAnswer() async throws {
    try await mailboxes.insert(
      MailboxRecord(did: Self.newDid, wakeKey: Data(repeating: 2, count: 32)))
    try await mailboxes.bindRotation(did: Self.newDid, conversation: "chat-1", oldDid: Self.ours)

    let peer = try #require(try await storage.calls.peer(from: Self.peer, to: Self.newDid))
    #expect(peer.ourDid == Self.newDid)
  }

  @Test("a ring from a stranger or to a DID of no move is for no chat")
  func strangersAreDropped() async throws {
    try await mailboxes.insert(
      MailboxRecord(
        did: Self.ours, conversation: "chat-1", wakeKey: Data(repeating: 2, count: 32),
        state: .active))
    try await mailboxes.bindMoveBack(did: Self.ours, newDid: Self.newDid)

    #expect(try await storage.calls.peer(from: "did:peer:2.EzStranger", to: Self.newDid) == nil)
    #expect(try await storage.calls.peer(from: Self.peer, to: "did:peer:2.EzOther") == nil)
  }

  @Test("a blocked chat is told from a stranger, also at the new DID of a move back that waits")
  func blockedChatIsTold() async throws {
    try await mailboxes.insert(
      MailboxRecord(
        did: Self.ours, conversation: "chat-1", wakeKey: Data(repeating: 2, count: 32),
        state: .active))
    try await mailboxes.bindMoveBack(did: Self.ours, newDid: Self.newDid)
    #expect(try await !storage.calls.isBlocked(from: Self.peer, to: Self.newDid))

    try await storage.conversations.setBlocked(conversationId: "chat-1", blocked: true)

    #expect(try await storage.calls.isBlocked(from: Self.peer, to: Self.newDid))
    #expect(try await storage.calls.isBlocked(from: Self.peer, to: Self.ours))
    #expect(try await !storage.calls.isBlocked(from: "did:peer:2.EzStranger", to: Self.ours))
  }
}
