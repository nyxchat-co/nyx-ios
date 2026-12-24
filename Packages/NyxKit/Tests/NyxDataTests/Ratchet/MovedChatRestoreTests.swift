import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// Alice's chat moved to another DID, and then her phone was restored from a backup older than the
/// move: it speaks as the DID she had before. Bob's service, over the real directory and stores.
@Suite(.timeLimit(.minutes(1)))
struct MovedChatRestoreTests {
  private static let bob = "did:peer:2.EzBob"
  private static let elsewhere = "did:peer:2.EzBobElsewhere"
  private static let former = "did:peer:2.EzAlice"
  private static let moved = "did:peer:2.EzAliceMoved"
  private static let carol = "did:peer:2.EzCarol"
  private static let movedAt: Int64 = 1_700_000_000_000

  private let storage: TestDatabase
  private let clock = ManualClock(wallMillis: MovedChatRestoreTests.movedAt + 60_000)
  private let service: RatchetService
  /// Alice's phone; each account in it has keys of its own.
  private let alice: RatchetPeer

  init() async throws {
    let storage = try TestDatabase()
    self.storage = storage
    service = RatchetService(
      store: storage.ratchet,
      journal: InboxJournalRecorder(
        store: storage.inboxJournal, maxAttempts: AppConstants.WebSocket.inboxMaxHandlerAttempts),
      transaction: GRDBTransactionRunner(database: storage.database),
      cryptoProvider: try FixedKeyCryptoProvider(seed: 1),
      directory: StoreRatchetPeerDirectory(
        conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
        groupInviteStore: GroupInviteStore(database: storage.database),
        messageStore: storage.messages, contactStore: storage.contacts,
        deviceStore: storage.deviceStore, history: FixedRestoredHistory(nil),
        devices: storage.devices),
      initSender: { RecordingInitSender() }, clock: clock)
    alice = try RatchetPeer(did: Self.former, clock: clock, seed: 5)

    var contact = participant(Self.moved, "Alice", isCurrentUser: false)
    contact.formerDid = Self.former
    contact.formerUntil = Self.movedAt
    try await storage.insert(
      conversationRecord(
        id: "c-alice", participants: [participant(Self.bob, "", isCurrentUser: true), contact]),
      conversationRecord(
        id: "c-carol",
        participants: [
          participant(Self.elsewhere, "", isCurrentUser: true),
          participant(Self.carol, "Carol", isCurrentUser: false),
        ]))
    try await storage.messages.insertNewMessage(
      MessageRecord(
        id: "m-1", wireId: "m-1", conversationId: "c-alice", senderId: Self.moved,
        content: "from the mailbox", timestamp: Self.movedAt + 1, status: "DELIVERED",
        type: "TEXT"))
    try await service.rebindPeer(
      ourDid: Self.bob, oldPeerDid: Self.former, newPeerDid: Self.moved,
      bundle: try await alice.service.mintBundle(ourDid: Self.moved))
  }

  private func initFrom(
    _ from: String = former, to ourDid: String = bob, reason: String = "restored",
    at millis: Int64? = nil, spoil: (inout JSONObject) -> Void = { _ in }
  ) async throws -> InitOutcome {
    var body = try await alice.service.mintBundle(ourDid: from).encoded()
    body.put("reason", reason)
    body.put("have_until", Int64(1_000))
    spoil(&body)
    return try await service.acceptInit(
      ourDid: ourDid, peerDid: from,
      createdTimeSeconds: (millis ?? clock.currentTimeMillis) / 1_000, body: body)
  }

  private func contact(of chat: String = "c-alice") async throws -> Participant? {
    try await storage.conversations.getConversationById(chat)
      .map { ConversationMapper.toDomainModel($0) }?.participants.first { !$0.isCurrentUser }
  }

  private func sessions(with peer: String) async throws -> Int {
    try await storage.ratchet.sessionCount(ourDid: Self.bob, peerDid: peer)
  }

  @Test(
    "the restored phone gets its chat back on the DID it had before, is owed the history, and is no longer verified, in a hidden chat too",
    arguments: [false, true])
  func takenBack(hidden: Bool) async throws {
    try await storage.database.write { db in
      try db.execute(
        sql: "UPDATE conversations SET verified_via = 'SCAN', verified_at = 1, is_hidden = ?",
        arguments: [hidden])
    }
    try await storage.contacts.insertContact(
      ContactRecord(id: "c-alice", displayName: "Alice", did: Self.moved))
    let invites = GroupInviteStore(database: storage.database)
    try await invites.insertIncomingInvite(
      IncomingGroupInviteRecord(
        id: "i-1", groupId: "g-1", inviterGroupDid: "did:group:alice",
        inviterPairwiseDid: Self.moved, inviterName: "Alice", nonce: "n-1", receivedAt: 1,
        status: "ACCEPTED"))

    #expect(try await initFrom() == .acceptedFormerDid)

    #expect(try await contact() == participant(Self.former, "Alice", isCurrentUser: false))
    let chat = try await storage.conversations.getConversationById("c-alice")
    #expect(chat?.verifiedVia == nil && chat?.isHidden == hidden)
    #expect(try await sessions(with: Self.moved) == 0)
    #expect(try await sessions(with: Self.former) == 1)
    #expect(try await storage.contacts.getContactById("c-alice")?.did == Self.former)
    // The group member stays tied to the contact
    #expect(
      try await invites.getIncomingInviteById("i-1")?.inviterPairwiseDid == Self.former)
    let owed = try #require(try await service.owedOf(ourDid: Self.bob, peerDid: Self.former))
    #expect(owed.hello && owed.resend && owed.haveUntil == 1_000)
    let messages = try await storage.database.read { db in try MessageRecord.fetchAll(db) }
    #expect(messages.first { $0.id == "m-1" }?.senderId == Self.former)
    #expect(
      messages.contains { $0.content == SystemLineCodec.restoredContent(did: Self.former) })

    // The DID it had meanwhile is a stranger's now
    clock.advance(by: .seconds(3_600))
    #expect(try await initFrom(Self.moved) == .refusedUnknownPeer)
  }

  @Test("an init from the former DID changes nothing unless a restore of that chat sent it later")
  func refused() async throws {
    let before = try await contact()

    for reason in ["failed", "new", "rekey"] {
      #expect(try await initFrom(reason: reason) == .refusedUnknownPeer)
    }
    #expect(try await initFrom(at: Self.movedAt) == .refusedStale)
    #expect(try await initFrom(to: Self.elsewhere) == .refusedUnknownPeer)
    #expect(try await initFrom("did:peer:2.EzMallory") == .refusedUnknownPeer)
    // A key of low order, which the engine refuses once the old pair is already dropped
    #expect(
      try await initFrom { $0.put("ik", Base64Url.encode(Data(repeating: 0, count: 32))) }
        == .refusedMalformed)

    #expect(try await contact() == before)
    #expect(try await contact(of: "c-carol")?.userId == Self.carol)
    #expect(try await sessions(with: Self.moved) == 1)
    #expect(try await sessions(with: Self.former) == 0)

    // At most one init in ten minutes, counted over both DIDs of the contact
    #expect(try await initFrom(Self.moved) == .accepted)
    #expect(try await initFrom() == .refusedRateLimited)
    #expect(try await sessions(with: Self.moved) == 1)

    try await storage.conversations.deleteConversationById("c-alice")
    clock.advance(by: .seconds(3_600))
    #expect(try await initFrom() == .refusedUnknownPeer)
  }
}
