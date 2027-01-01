import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// Alice's chat moved to another DID, and then her phone was restored from a backup older than the
/// move: it speaks as the DID she had before. Bob's device, over the real inbound pipeline, ratchet
/// service, peer directory and stores.
@Suite(.timeLimit(.minutes(1)))
struct MovedChatRestoreTests {
  private static let bob = "did:peer:2.EzBob"
  private static let elsewhere = "did:peer:2.EzBobElsewhere"
  private static let former = "did:peer:2.EzAlice"
  private static let moved = "did:peer:2.EzMoved"
  private static let carol = "did:peer:2.EzCarol"
  /// An hour ago in whole seconds, so that a time read off the device's own clock shows.
  private static let movedAt =
    (SystemClock().currentTimeMillis / 1_000 - 3_600) * 1_000

  private let storage: TestDatabase
  private let clock = ManualClock(wallMillis: MovedChatRestoreTests.movedAt + 60_000)
  private let service: RatchetService
  private let pipeline: InboundPipelineFixture
  /// For each time the backup was marked as out of date, whether that was inside a transaction.
  private let backupMarks = OSAllocatedUnfairLock(initialState: [Bool]())
  /// The DIDs of ours that were to be advertised again after a move back.
  private let advertised = OSAllocatedUnfairLock(initialState: [String]())
  /// The DIDs whose marks were to be forgotten, and whether that was inside a transaction.
  private let forgotten = OSAllocatedUnfairLock(initialState: [(did: String, inside: Bool)]())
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
    let conversations = storage.conversations
    pipeline = try InboundPipelineFixture(
      database: storage, ratchet: service,
      isBlockedPeer: { (try? await conversations.isBlockedPeer($0)) ?? false })

    try await storage.insert(
      conversationRecord(
        id: "c-alice",
        participants: [
          participant(Self.bob, "", isCurrentUser: true),
          participant(Self.former, "Alice", isCurrentUser: false),
        ]),
      conversationRecord(
        id: "c-carol",
        participants: [
          participant(Self.elsewhere, "", isCurrentUser: true),
          participant(Self.carol, "Carol", isCurrentUser: false),
        ]))
    try await pipeline.fakes.signIn()
    handleMovesAndInits()
  }

  /// Registers the receivers of a `did-rebind` and an `init`, over the ratchet service.
  private func handleMovesAndInits() {
    let service = service
    let navia = FakeNaviaRepository()
    navia.stub {
      $0.rebindRatchetPeer = { ourDid, oldPeerDid, newPeerDid, bundle, alongside in
        do {
          try await service.rebindPeer(
            ourDid: ourDid, oldPeerDid: oldPeerDid, newPeerDid: newPeerDid, bundle: bundle,
            alongside: alongside)
          return .success(())
        } catch { return .error(.generalError(message: "no")) }
      }
    }
    let moves = DidRebindRepositoryImpl(
      naviaRepository: navia, conversationStore: storage.conversations,
      messageStore: storage.messages, contactStore: storage.contacts,
      groupMemberStore: storage.groupMembers,
      groupInviteStore: GroupInviteStore(database: storage.database),
      mediatorDidRepository: FakeMediatorDidRepository(),
      mediatorDID: InboundPipelineFixture.mediatorDID)
    let directory = FakeRatchetDirectory()
    let sessions = RatchetSessionsImpl(
      service: { service }, messages: { FakeMessageRepository() }, directory: directory,
      initSender: { RatchetSessionsImplTests.StubHelloSender() },
      control: { FakeControlOutboxRepository() },
      movedBack: { [advertised] ours in advertised.withLock { $0.append(ours) } },
      backupOutdated: { [backupMarks] in
        backupMarks.withLock { $0.append(TransactionSession.current != nil) }
      },
      forgetMarks: { [forgotten] did in
        let inside = TransactionSession.current != nil
        forgotten.withLock { $0.append((did, inside)) }
      }, clock: clock, ownRootNaming: { _ in nil }, firstWriteHeld: { _ in false },
      firstWriteAsked: { _ in }, introductions: nil)
    pipeline.manager.addMessageHandler(id: "moves") { json in
      if try JSONObject(parsing: json).optString("type") == DIDCommType.didRebind.rawValue {
        try await moves.applyDidRebind(messageJson: json)
      }
    }
    pipeline.manager.addMessageHandler(id: "inits") { await sessions.handleInit($0) }
  }

  /// A frame of Alice's former DID, taken off the socket.
  private func deliver(
    _ delivery: String, type: String, body: String, createdAt millis: Int64
  ) async throws {
    pipeline.navia.stubUnpack(
      delivery,
      to: InboundPipelineFixture.message(
        "id-" + delivery, type: type, body: body, from: Self.former, to: Self.bob,
        createdTime: UInt64(millis / 1_000)))
    try await pipeline.receive(InboundPipelineFixture.delivery(delivery, delivery))
  }

  /// `phone` tells Bob, in the ratchet, that the chat goes on under the new DID.
  private func move(
    by phone: RatchetPeer, at millis: Int64 = MovedChatRestoreTests.movedAt
  ) async throws {
    _ = try await phone.service.startOutbound(
      ourDid: Self.former, peerDid: Self.bob,
      bundle: try await service.mintBundle(ourDid: Self.bob))
    let body = DidRebindBody.encoded(
      did: Self.moved, bundle: try await phone.service.mintBundle(ourDid: Self.moved))
    let ct = try await phone.service.encrypt(
      ourDid: Self.former, peerDid: Self.bob,
      plaintext: RatchetWire.innerBytes(
        id: "move", type: DIDCommType.didRebind.rawValue, body: body.serialized() ?? "",
        createdTime: millis))
    try await deliver(
      "move", type: RatchetWire.typeMsg, body: RatchetWire.outerBody(ct), createdAt: millis)
  }

  private func initBody(
    of phone: RatchetPeer, as did: String = former, reason: String = "restored"
  ) async throws -> JSONObject {
    var body = try await phone.service.mintBundle(ourDid: did).encoded()
    body.put("reason", reason)
    body.put("have_until", Int64(1_000))
    return body
  }

  private func initFrom(
    _ from: String = former, to ourDid: String = bob, reason: String = "restored",
    at millis: Int64? = nil, spoil: (inout JSONObject) -> Void = { _ in }
  ) async throws -> InitOutcome {
    var body = try await initBody(of: alice, as: from, reason: reason)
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
    "the restored phone gets its chat back on the DID it had before, is owed no history, and is no longer verified, in a hidden chat too",
    arguments: [false, true])
  func takenBack(hidden: Bool) async throws {
    try await move(by: alice)
    try await storage.messages.insertNewMessage(
      MessageRecord(
        id: "m-1", wireId: "m-1", conversationId: "c-alice", senderId: Self.moved,
        content: "from the mailbox", timestamp: Self.movedAt + 1, status: "DELIVERED",
        type: "TEXT"))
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
    try await storage.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: Self.moved, deviceDid: "did:peer:2.EzAliceLaptop", ik: Data([1]),
        thisDevice: false, retiredAt: nil, ownerDeviceId: nil, provisional: false))
    try await storage.conversations.setContactPicture(
      conversationId: "c-alice", jpeg: Data([0xFF, 0xD8, 0xFF, 1]), now: 1)

    #expect(try await initFrom() == .acceptedFormerDid)

    #expect(try await contact() == participant(Self.former, "Alice", isCurrentUser: false))
    let chat = try await storage.conversations.getConversationById("c-alice")
    #expect(chat?.verifiedVia == nil && chat?.isHidden == hidden)
    #expect(try await sessions(with: Self.moved) == 0)
    #expect(try await sessions(with: Self.former) == 1)
    #expect(try await storage.contacts.getContactById("c-alice")?.did == Self.former)
    #expect(try await storage.conversations.contactPictureJpeg(conversationId: "c-alice") != nil)
    // The group member stays tied to the contact
    #expect(
      try await invites.getIncomingInviteById("i-1")?.inviterPairwiseDid == Self.former)
    let owed = try #require(try await service.owedOf(ourDid: Self.bob, peerDid: Self.former))
    #expect(owed.hello && !owed.resend && owed.haveUntil == nil)
    let messages = try await storage.database.read { db in try MessageRecord.fetchAll(db) }
    #expect(messages.first { $0.id == "m-1" }?.senderId == Self.former)
    #expect(
      messages.filter { $0.content == SystemLineCodec.restoredContent(did: Self.former) }
        .map(\.conversationId) == ["c-alice"])
    #expect(
      try await storage.deviceStore.linkedDevices(of: Self.former).map(\.deviceDid)
        == ["did:peer:2.EzAliceLaptop"])

    // The DID it had meanwhile is a stranger's now
    clock.advance(by: .seconds(3_600))
    #expect(try await initFrom(Self.moved) == .refusedUnknownPeer)
  }

  @Test("an init from the former DID changes nothing unless a restore of that chat sent it later")
  func refused() async throws {
    try await move(by: alice)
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

  @Test("a move and a restore made while Bob was offline are both applied, the restore last")
  func restoredWhileThePeerWasOffline() async throws {
    let restored = try RatchetPeer(did: Self.former, clock: clock, seed: 6)
    let body = try await initBody(of: restored).serialized() ?? ""

    try await move(by: alice)
    try await deliver(
      "init", type: RatchetWire.typeInit, body: body, createdAt: Self.movedAt + 60_000)

    #expect(try await contact() == participant(Self.former, "Alice", isCurrentUser: false))
    // The mark is made with the move back, so a crash cannot lose it
    #expect(backupMarks.withLock { $0 } == [true])
    #expect(advertised.withLock { $0 } == [Self.bob])
  }

  @Test("the DID the contact leaves takes no more marks, once the move back is committed")
  func forgetsTheMarksOfTheLeftDid() async throws {
    try await move(by: alice)

    let body = try await initBody(of: alice).serialized() ?? ""
    try await deliver(
      "init", type: RatchetWire.typeInit, body: body, createdAt: Self.movedAt + 60_000)

    #expect(forgotten.withLock { $0.map(\.did) } == [Self.moved])
    #expect(forgotten.withLock { $0.map(\.inside) } == [false])
  }

  @Test(
    "the former DID is not taken back once another chat or a group member holds it",
    arguments: ["chat", "former DID of a chat", "group member"])
  func heldElsewhere(holder: String) async throws {
    try await move(by: alice)
    let before = try await contact()
    switch holder {
    case "group member":
      _ = try await storage.groupMembers.insertMember(
        GroupMemberRecord(
          groupId: "g-1", groupDid: Self.former, displayName: "Mallory", addedAt: 0))
    default:
      var mallory = participant(Self.former, "Mallory", isCurrentUser: false)
      if holder != "chat" {
        mallory.userId = "did:peer:2.EzMallory"
        mallory.formerDid = Self.former
      }
      try await storage.insert(
        conversationRecord(
          id: "c-mallory",
          participants: [participant(Self.elsewhere, "", isCurrentUser: true), mallory]))
    }

    #expect(try await initFrom() == .refusedUnknownPeer)

    #expect(try await contact() == before)
    #expect(try await sessions(with: Self.moved) == 1)
    #expect(try await sessions(with: Self.former) == 0)
  }

  @Test("a row left under the former DID neither stops the chat going back nor owes it history")
  func leftoverRow() async throws {
    try await move(by: alice)
    // A send that held the former DID while the chat moved
    try await storage.ratchet.putPeer(
      RatchetPeerRecord(
        ourDid: Self.bob, peerDid: Self.former, peerIk: nil, lastInitTime: 0,
        initSentAt: clock.currentTimeMillis, resendOwed: true))

    #expect(try await initFrom() == .acceptedFormerDid)

    #expect(try await contact()?.userId == Self.former)
    let owed = try #require(try await service.owedOf(ourDid: Self.bob, peerDid: Self.former))
    #expect(owed.hello && !owed.resend)
  }

  @Test(
    "an init taken before the move and played again after it changes nothing, though its clock ran ahead and the journal has forgotten it"
  )
  func replayedInitIsRefused() async throws {
    let restored = try RatchetPeer(did: Self.former, clock: clock, seed: 6)
    let body = try await initBody(of: restored).serialized() ?? ""
    let ahead = Self.movedAt + 5 * 86_400_000
    try await deliver("init", type: RatchetWire.typeInit, body: body, createdAt: ahead)
    #expect(
      try await storage.ratchet.getPeer(ourDid: Self.bob, peerDid: Self.former)?.lastInitTime
        == ahead / 1_000)

    try await move(by: restored)
    #expect(try await contact()?.userId == Self.moved)
    clock.advance(by: .seconds(32 * 86_400))
    _ = try await storage.inboxJournal.pruneSettledBefore(.max)
    try await deliver("init-again", type: RatchetWire.typeInit, body: body, createdAt: ahead)

    #expect(try await contact()?.userId == Self.moved)
    #expect(try await sessions(with: Self.moved) == 1)
  }

  @Test("a blocked contact that comes back on its former DID stays blocked")
  func staysBlocked() async throws {
    try await move(by: alice)
    try await storage.conversations.setBlocked(conversationId: "c-alice", blocked: true)

    let body = try await initBody(of: alice).serialized() ?? ""
    try await deliver(
      "init", type: RatchetWire.typeInit, body: body, createdAt: Self.movedAt + 60_000)

    #expect(try await contact()?.userId == Self.former)
    #expect(try await storage.conversations.isBlockedPeer(Self.former))
  }
}
