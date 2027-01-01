import Foundation
import GRDB
import NyxDomain
import NyxNavia
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxFoundation
@testable import NyxPersistence

/// The tests of `WhistleRepositoryImplTests` on thread rebind over the real ratchet; fixtures.
extension WhistleRepositoryImplTests {
  // MARK: Thread rebind over the real ratchet

  @Test(
    "after the switch a frame, an init and a rebind from the old DID are dropped and nothing answers it"
  )
  func rebindForgetsTheOldDidForGood() async throws {
    let scene = try await givenRebindScene()
    // What the organisation's session sent on the old DID, still on its way
    let late = try await scene.org.seal("late-1", to: scene.source)
    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson(
        bundle: try await scene.next.service.mintBundle(ourDid: scene.next.did)))
    #expect(try await organisationDid() == WhistleRepositoryImplFixture.newThreadDid)

    // A frame, an init and another rebind from the old DID
    let frame = try await scene.receiveAtSource(late, from: WhistleRepositoryImplFixture.threadDid)
    let envelope = try #require(
      try await scene.org.service.buildInit(
        ourDid: WhistleRepositoryImplFixture.threadDid,
        peerDid: WhistleRepositoryImplFixture.whistleDid, reason: .new))
    let initOutcome = try await scene.service.acceptInit(
      ourDid: WhistleRepositoryImplFixture.whistleDid,
      peerDid: WhistleRepositoryImplFixture.threadDid,
      createdTimeSeconds: clock.currentTimeMillis / 1_000,
      body: try JSONObject(parsing: envelope).optJSONObject("body"))
    let again = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson(
        newThreadDid: WhistleRepositoryImplFixture.secondNewThreadDid,
        bundle: try await scene.next.service.mintBundle(ourDid: scene.next.did)))

    // Dropped: nothing opened, no session or peer for the old DID, and no init left for it
    #expect(frame.dropReason != nil)
    #expect(initOutcome == .refusedUnknownPeer)
    #expect(again == .unchanged)
    let ratchet = storage.ratchet
    #expect(
      try await ratchet.sessionCount(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.threadDid) == 0)
    #expect(
      try await ratchet.getPeer(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.threadDid) == nil)
    #expect(try await organisationDid() == WhistleRepositoryImplFixture.newThreadDid)
    #expect(scene.asks.all.isEmpty)
    #expect(ratchetMoveCount() == 1)
  }

  @Test("a thread that moved can move again from its new DID")
  func rebindTwice() async throws {
    let scene = try await givenRebindScene()
    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson(
        bundle: try await scene.next.service.mintBundle(ourDid: scene.next.did)))
    let third = try RatchetPeer(
      did: WhistleRepositoryImplFixture.secondNewThreadDid, clock: clock, seed: 5)

    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson(
        from: WhistleRepositoryImplFixture.newThreadDid,
        newThreadDid: WhistleRepositoryImplFixture.secondNewThreadDid,
        bundle: try await third.service.mintBundle(ourDid: third.did)))

    #expect(try await organisationDid() == WhistleRepositoryImplFixture.secondNewThreadDid)
    let ratchet = storage.ratchet
    #expect(
      try await ratchet.sessionCount(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.newThreadDid) == 0
    )
    #expect(
      try await ratchet.getPeer(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.newThreadDid) == nil)
    #expect(
      try await ratchet.sessionCount(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.secondNewThreadDid) == 1)
  }

  @Test(
    "the first frame to the new DID is a pre-key message, and what was sent and not delivered is owed"
  )
  func rebindRoundTrip() async throws {
    let scene = try await givenRebindScene()
    try await storeThreadMessage(
      "theirs", wireId: "org-1", sender: WhistleRepositoryImplFixture.threadDid)
    // A message of ours the organisation never confirmed, and one it did
    try await storeThreadMessage(
      "sent", wireId: "own-1", sender: WhistleRepositoryImplFixture.whistleDid, status: .sent)
    try await storeThreadMessage(
      "confirmed", wireId: "own-2", sender: WhistleRepositoryImplFixture.whistleDid,
      status: .delivered)

    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson(
        bundle: try await scene.next.service.mintBundle(ourDid: scene.next.did)))

    // The owed first frame is a pre-key message the new DID opens, in a lineage of its own
    let owed = try #require(
      try await scene.service.owedOf(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.newThreadDid))
    #expect(owed.hello && owed.resend && owed.haveUntil == nil)
    let hello = try await scene.service.encrypt(
      ourDid: WhistleRepositoryImplFixture.whistleDid,
      peerDid: WhistleRepositoryImplFixture.newThreadDid,
      plaintext: RatchetWire.innerBytes(
        id: "hello-1", type: RatchetWire.typeHello, body: "{}",
        createdTime: WhistleRepositoryImplFixture.now))
    #expect(try await scene.next.receive(hello, from: scene.source).row?.messageId == "hello-1")
    #expect(try await scene.org.receive(hello, from: scene.source).dropReason != nil)

    // What the resend reads is ours alone: the organisation's old messages are not ours to send
    // again, which is what moving `sender_id` with the DID keeps true
    let resendable = try await storage.messages.getOwnMessagesSince(
      conversationId: WhistleRepositoryImplFixture.conversationId,
      peerDid: WhistleRepositoryImplFixture.newThreadDid,
      statuses: [MessageStatus.sent.rawValue], after: 0, leftAfter: -1, heldStatuses: [],
      heldAfter: 0,
      limit: 100)
    #expect(resendable.map(\.id) == ["sent"])
    // And an organisation resend of an id stored under the old DID, now from the new one, finds it
    #expect(
      try await storage.messages.findBySenderAndWireId(
        senderDid: WhistleRepositoryImplFixture.newThreadDid, wireId: "org-1")?.id == "theirs")
    #expect(
      try await storage.messages.findBySenderAndWireId(
        senderDid: WhistleRepositoryImplFixture.threadDid, wireId: "org-1") == nil)
  }

  @Test(
    "a rebind whose participant write fails leaves the old pair in place and owes the new DID nothing"
  )
  func rebindFailureKeepsTheOldPair() async throws {
    // Given a thread on a real session, a late frame of the organisation on it, a message of ours
    // the organisation never confirmed, and a database that cannot write the participant
    let scene = try await givenRebindScene()
    let late = try await scene.org.seal("late-1", to: scene.source)
    try await storeThreadMessage(
      "sent", wireId: "own-1", sender: WhistleRepositoryImplFixture.whistleDid, status: .sent)
    try await storage.failWrites(
      "participants", on: "conversations", event: "UPDATE OF participants", message: "disk full")
    let ratchet = storage.ratchet
    let before = try await ratchet.sessionsOf(
      ourDid: WhistleRepositoryImplFixture.whistleDid,
      peerDid: WhistleRepositoryImplFixture.threadDid)

    // When the rebind is taken
    await #expect(throws: (any Error).self) {
      _ = try await repository.handleWhistleRebind(
        messageJson: WhistleRepositoryImplFixture.rebindJson(
          bundle: try await scene.next.service.mintBundle(ourDid: scene.next.did)))
    }

    // Then the pair is as it was, and nothing is owed to the new DID
    #expect(
      try await ratchet.sessionsOf(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.threadDid) == before
    )
    #expect(
      try await ratchet.getPeer(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.threadDid) != nil)
    #expect(
      try await ratchet.sessionCount(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.newThreadDid) == 0
    )
    #expect(
      try await ratchet.getPeer(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.newThreadDid) == nil)
    #expect(
      try await scene.service.owedOf(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.newThreadDid)
        == nil)
    #expect(try await organisationDid() == WhistleRepositoryImplFixture.threadDid)

    // And the flush loop has nothing to serve for it: a session nudged behind it is the only pair
    // it works on, and no hello leaves for the new DID
    let hello = ObservingHelloSender { nil }
    let messages = FakeMessageRepository()
    let marker = try RatchetPeer(did: "did:peer:2.EzMarker", clock: clock, seed: 6)
    let flushing = Task {
      await RatchetSessionsImpl(
        service: { scene.service }, messages: { messages }, directory: scene.directory,
        initSender: { hello }, control: { FakeControlOutboxRepository() },
        ownRootNaming: { _ in nil }, firstWriteHeld: { _ in false },
        firstWriteAsked: { _ in }, introductions: nil
      ).flushUntilCancelled {}
    }
    try await Task.sleep(for: .milliseconds(100))
    _ = try await scene.service.startOutbound(
      ourDid: WhistleRepositoryImplFixture.whistleDid, peerDid: marker.did,
      bundle: try await marker.service.mintBundle(ourDid: marker.did))
    let deadline = ContinuousClock.now + .seconds(20)
    while ContinuousClock.now < deadline,
      !messages.calls.contains(
        .flushAwaitingSession(ourDid: WhistleRepositoryImplFixture.whistleDid, peerDid: marker.did))
    {
      try await Task.sleep(for: .milliseconds(20))
    }
    flushing.cancel()
    #expect(hello.seen.isEmpty)
    #expect(
      !messages.calls.contains(
        .flushAwaitingSession(
          ourDid: WhistleRepositoryImplFixture.whistleDid,
          peerDid: WhistleRepositoryImplFixture.newThreadDid)))

    // A late frame of the old DID still opens, and no init goes to it
    let frame = try await scene.receiveAtSource(late, from: WhistleRepositoryImplFixture.threadDid)
    #expect(frame.dropReason == nil)
    #expect(scene.asks.all.isEmpty)
  }

  @Test("the hello and the resend to the new DID leave only once the thread names it")
  func rebindServesAfterTheThreadMoved() async throws {
    // Given a flush loop over the real service, whose hello and resend note which DID the
    // organisation participant had when they ran
    let scene = try await givenRebindScene()
    try await storeThreadMessage(
      "sent", wireId: "own-1", sender: WhistleRepositoryImplFixture.whistleDid, status: .sent)
    let conversations = storage.conversations
    @Sendable func participant() async -> String? {
      try? await conversations.getConversationById(WhistleRepositoryImplFixture.conversationId)
        .map { ConversationMapper.toDomainModel($0) }?.participants
        .first { !$0.isCurrentUser }?.userId
    }
    let hello = ObservingHelloSender { await participant() }
    let resent = OSAllocatedUnfairLock(initialState: [String]())
    let messages = FakeMessageRepository()
    messages.stub {
      $0.resendUndelivered = { _, peerDid, _ in
        let did = await participant()
        resent.withLock { $0.append("\(peerDid) \(did ?? "?")") }
      }
    }
    let flushing = Task {
      await RatchetSessionsImpl(
        service: { scene.service }, messages: { messages }, directory: scene.directory,
        initSender: { hello }, control: { FakeControlOutboxRepository() },
        ownRootNaming: { _ in nil }, firstWriteHeld: { _ in false },
        firstWriteAsked: { _ in }, introductions: nil
      ).flushUntilCancelled {}
    }
    try await Task.sleep(for: .milliseconds(100))

    // When the rebind is applied
    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson(
        bundle: try await scene.next.service.mintBundle(ourDid: scene.next.did)))
    let deadline = ContinuousClock.now + .seconds(20)
    while ContinuousClock.now < deadline, resent.withLock({ $0.isEmpty }) {
      try await Task.sleep(for: .milliseconds(20))
    }
    flushing.cancel()

    // Then both ran for the new DID, with the thread already on it
    #expect(
      hello.seen == [
        "\(WhistleRepositoryImplFixture.newThreadDid) \(WhistleRepositoryImplFixture.newThreadDid)"
      ])
    #expect(
      resent.withLock { $0 } == [
        "\(WhistleRepositoryImplFixture.newThreadDid) \(WhistleRepositoryImplFixture.newThreadDid)"
      ])
  }

  @Test("a quote of the organisation's message names the new DID after a rebind and still finds it")
  func rebindMovesQuotes() async throws {
    // Given a reply of ours that quotes an organisation message, one that quotes our own, and a
    // message that quotes nothing
    try await givenActiveThread()
    try await storeThreadMessage(
      "theirs", wireId: "org-1", sender: WhistleRepositoryImplFixture.threadDid)
    try await storeThreadMessage(
      "reply", wireId: "own-1", sender: WhistleRepositoryImplFixture.whistleDid)
    try await storeThreadMessage(
      "self", wireId: "own-2", sender: WhistleRepositoryImplFixture.whistleDid)
    try await storeThreadMessage(
      "plain", wireId: "own-3", sender: WhistleRepositoryImplFixture.whistleDid)
    let ofTheirs = ReplyTo(
      id: "org-1", senderId: WhistleRepositoryImplFixture.threadDid, kind: .text,
      text: "text theirs")
    let ofOurs = ReplyTo(
      id: "own-1", senderId: WhistleRepositoryImplFixture.whistleDid, kind: .text,
      text: "text reply")
    try await storage.messages.updateReplyQuote(
      messageId: "reply", quote: ReplyToCodec.encode(ofTheirs))
    try await storage.messages.updateReplyQuote(
      messageId: "self", quote: ReplyToCodec.encode(ofOurs))
    let ownQuoteBefore = try #require(
      try await threadMessages().first { $0.id == "self" }?.replyQuote)

    // When the organisation moves the thread
    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson())

    // Then the quote names the new DID, the rest of it is as it was, and the original is found
    // under the DID the quote names
    let rows = try await threadMessages()
    var moved = ofTheirs
    moved.senderId = WhistleRepositoryImplFixture.newThreadDid
    #expect(
      ReplyToCodec.decode(try #require(rows.first { $0.id == "reply" }?.replyQuote)) == moved)
    #expect(try #require(rows.first { $0.id == "self" }?.replyQuote) == ownQuoteBefore)
    #expect(rows.first { $0.id == "plain" }?.replyQuote == nil)
    #expect(
      try await storage.messages.findBySenderAndWireId(
        senderDid: moved.senderId, wireId: moved.id)?.id == "theirs")
  }

  @Test("a rebind that is undone leaves the quotes as they were")
  func rebindFailureKeepsTheQuotes() async throws {
    let scene = try await givenRebindScene()
    try await storeThreadMessage(
      "theirs", wireId: "org-1", sender: WhistleRepositoryImplFixture.threadDid)
    try await storeThreadMessage(
      "reply", wireId: "own-1", sender: WhistleRepositoryImplFixture.whistleDid)
    try await storage.messages.updateReplyQuote(
      messageId: "reply",
      quote: ReplyToCodec.encode(
        ReplyTo(
          id: "org-1", senderId: WhistleRepositoryImplFixture.threadDid, kind: .text,
          text: "text theirs")))
    let before = try await threadMessages()
    try await storage.failWrites(
      "participants", on: "conversations", event: "UPDATE OF participants", message: "disk full")

    let json = WhistleRepositoryImplFixture.rebindJson(
      bundle: try await scene.next.service.mintBundle(ourDid: scene.next.did))

    await #expect(throws: (any Error).self) {
      _ = try await repository.handleWhistleRebind(messageJson: json)
    }

    #expect(try await threadMessages() == before)
  }

  @Test(
    "after the switch an opener close that names the new DID closes the thread, and one that names the old does not"
  )
  func rebindOpenerCloses() async throws {
    try await givenActiveThread()
    cacheDirectory()
    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson())

    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.openerCloseJson(
        threadDid: WhistleRepositoryImplFixture.threadDid))
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .active)

    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.openerCloseJson(
        threadDid: WhistleRepositoryImplFixture.newThreadDid))
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .closed)
  }

  // MARK: Fixtures

  /// `AppConstants.WebSocket.sendWaitForAuth` in milliseconds.
  static let wait = AppConstants.WebSocket.sendWaitForAuth.wholeMilliseconds

  /// Opens a whistle and brings its link up, so the open leaves.
  func open(
    firstMessage: String = WhistleRepositoryImplFixture.firstMessage
  ) async -> AppResult<String> {
    let result = await openLocally(firstMessage: firstMessage)
    if result.successValue != nil {
      try? await repository.onLinkUp(whistleDid: WhistleRepositoryImplFixture.whistleDid)
    }
    return result
  }

  /// Opens a whistle and stops there: the open is owed, nothing has been sent.
  func openLocally(
    firstMessage: String = WhistleRepositoryImplFixture.firstMessage
  ) async -> AppResult<String> {
    await Self.open(repository, firstMessage: firstMessage)
  }

  static func open(
    _ repository: WhistleRepositoryImpl,
    firstMessage: String = WhistleRepositoryImplFixture.firstMessage
  ) async -> AppResult<String> {
    await repository.openWhistle(
      orgId: WhistleRepositoryImplFixture.orgId,
      expectedDid: WhistleRepositoryImplFixture.openerDid, firstMessage: firstMessage)
  }

  func cacheDirectory() {
    orgDirectory.stub { $0.observeDirectory = { WhistleRepositoryImplFixture.cachedDirectory() } }
  }

  func answerOrganization(_ result: AppResult<Organization>) {
    orgDirectory.stub { $0.getOrganization = { _ in result } }
  }

  /// A pending whistle waiting for its accept: the secure record plus the local conversation.
  @discardableResult
  func givenPending(
    nonce: String = WhistleRepositoryImplFixture.nonce,
    whistleDid: String = WhistleRepositoryImplFixture.whistleDid,
    conversationId: String = WhistleRepositoryImplFixture.conversationId,
    status: ConversationStatus = .pending,
    isMuted: Bool = false
  ) async throws -> ConversationRecord {
    try putPendingRecord(nonce: nonce, whistleDid: whistleDid, conversationId: conversationId)
    let row = WhistleRepositoryImplFixture.pendingEntity(
      conversationId: conversationId, whistleDid: whistleDid, status: status, isMuted: isMuted)
    try await storage.conversations.insertConversation(row)
    return row
  }

  /// The pending record of a whistle in the secure store, as opening one writes it.
  func putPendingRecord(
    nonce: String = WhistleRepositoryImplFixture.nonce,
    whistleDid: String = WhistleRepositoryImplFixture.whistleDid,
    conversationId: String = WhistleRepositoryImplFixture.conversationId
  ) throws {
    var record = JSONObject()
    record.put("whistle_did", whistleDid)
    record.put("org_id", WhistleRepositoryImplFixture.orgId)
    record.put("opener_did", WhistleRepositoryImplFixture.openerDid)
    record.put("nonce", nonce)
    record.put("conversation_id", conversationId)
    record.put("created_at", Int64(0))
    secureStore.set(nonce, try #require(record.serialized()))
  }

  /// An accepted whistle: the organisation participant already carries the per-thread DID, so the
  /// query a close resolves through, the one ordinary message routing uses, reaches it.
  @discardableResult
  func givenActiveThread(status: ConversationStatus = .active, isMuted: Bool = false)
    async throws -> ConversationRecord
  {
    let row = WhistleRepositoryImplFixture.pendingEntity(
      peerDid: WhistleRepositoryImplFixture.threadDid, status: status, isMuted: isMuted)
    try await storage.conversations.insertConversation(row)
    return row
  }

  /// The pending-whistle index with `entries` (nonce and createdAt).
  func givenPendingIndex(_ entries: (String, Int64)...) {
    secureStore.set(
      WhistleRepositoryImpl.pendingIndexKey, WhistleRepositoryImplFixture.indexPayload(entries))
  }

  /// Expects the row of `row`'s id to be `row`, as it was written: no rebind, no status change.
  func expectUntouched(
    _ row: ConversationRecord, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    #expect(
      try await storage.conversations.getConversationById(row.id) == row,
      sourceLocation: sourceLocation)
  }

  /// Stores a message of the active thread, as `storeMessage` stores one.
  func storeThreadMessage(
    _ id: String, wireId: String, sender: String, status: MessageStatus = .delivered
  ) async throws {
    try await storage.messages.insertNewMessage(
      MessageMapper.toEntity(
        Message(
          id: id, conversationId: WhistleRepositoryImplFixture.conversationId, senderId: sender,
          content: "text \(id)",
          timestamp: WhistleRepositoryImplFixture.now, status: status, type: .text, wireId: wireId))
    )
  }

  /// The messages of the thread by id: (id, sender_id, wire_sender_id).
  func threadMessages() async throws -> [MessageRecord] {
    try await storage.database.read { db in
      try MessageRecord.fetchAll(db, sql: "SELECT * FROM messages ORDER BY id")
    }
  }

  /// The DID the thread's organisation participant names.
  func organisationDid() async throws -> String? {
    try await conversation(WhistleRepositoryImplFixture.conversationId).participants.first {
      !$0.isCurrentUser
    }?.userId
  }

  func ratchetMoveCount() -> Int {
    navia.calls.filter { if case .rebindRatchetPeer = $0 { true } else { false } }.count
  }

  func ratchetMoves() -> Bool { ratchetMoveCount() > 0 }

  /// Expects that nothing a refused rebind could change did change: the row as it was, no
  /// ratchet move, and no message filed under another sender.
  func expectRebindRefused(
    _ row: ConversationRecord, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    try await expectUntouched(row, sourceLocation: sourceLocation)
    #expect(!ratchetMoves(), sourceLocation: sourceLocation)
    let senders = try await threadMessages().map(\.wireSenderId)
    #expect(
      senders.allSatisfy {
        $0 == WhistleRepositoryImplFixture.threadDid
          || $0 == WhistleRepositoryImplFixture.whistleDid
      },
      sourceLocation: sourceLocation)
  }

  /// A thread with a real ratchet session between the source and the organisation's old DID.
  struct RebindScene {
    let service: RatchetService
    let directory: any RatchetPeerDirectory
    let asks: RecordingInitSender
    /// The organisation's old DID.
    let org: RatchetPeer
    /// The organisation's new DID.
    let next: RatchetPeer
    /// Stands for the source's DID where a `RatchetPeer` names the other side; its own service is
    /// never used.
    let source: RatchetPeer
    let clock: ManualClock

    /// `ct` from `peerDid` arriving at the source.
    func receiveAtSource(_ ct: Data, from peerDid: String) async throws -> RatchetReceiveOutcome {
      let digest = "digest-" + ct.base64EncodedString()
      let frame = RatchetFrame(
        ourDid: WhistleRepositoryImplFixture.whistleDid, peerDid: peerDid,
        to: [WhistleRepositoryImplFixture.whistleDid], ct: ct,
        frameDigest: digest, createdTimeSeconds: clock.currentTimeMillis / 1_000)
      let candidate = InboxRow(
        frameDigest: digest, senderDid: peerDid, messageId: "outer-" + digest, payload: "{}",
        state: .pending, receivedAt: clock.currentTimeMillis)
      return try await service.receive(frame, candidate: candidate) { "doc:" + $0.id }
    }
  }

  /// An active thread whose source holds a real ratchet service over this database and the
  /// real peer directory, with the organisation's old DID as its peer, and the navia fake routing
  /// the move to that service.
  func givenRebindScene() async throws -> RebindScene {
    try await givenActiveThread()
    let asks = RecordingInitSender()
    let directory = StoreRatchetPeerDirectory(
      conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
      groupInviteStore: GroupInviteStore(database: storage.database),
      messageStore: MessageStore(database: storage.database), contactStore: storage.contacts,
      deviceStore: storage.deviceStore, history: FixedRestoredHistory(nil),
      devices: storage.devices)
    let service = RatchetService(
      store: storage.ratchet,
      journal: InboxJournalRecorder(
        store: storage.inboxJournal, maxAttempts: AppConstants.WebSocket.inboxMaxHandlerAttempts),
      transaction: GRDBTransactionRunner(database: storage.database),
      cryptoProvider: try FixedKeyCryptoProvider(seed: 1),
      directory: directory, initSender: { asks }, clock: clock)
    navia.stub {
      $0.rebindRatchetPeer = { ourDid, oldPeerDid, newPeerDid, bundle, alongside in
        do {
          try await service.rebindPeer(
            ourDid: ourDid, oldPeerDid: oldPeerDid, newPeerDid: newPeerDid, bundle: bundle,
            alongside: alongside)
          return .success(())
        } catch {
          return .error(
            .generalError(
              message: "the move failed", cause: error is CancellationError ? error : nil))
        }
      }
    }
    let org = try RatchetPeer(did: WhistleRepositoryImplFixture.threadDid, clock: clock, seed: 2)
    let next = try RatchetPeer(
      did: WhistleRepositoryImplFixture.newThreadDid, clock: clock, seed: 3)
    let source = try RatchetPeer(
      did: WhistleRepositoryImplFixture.whistleDid, clock: clock, seed: 4)
    // The source scanned the organisation's bundle at the accept, and wrote its first message
    _ = try await service.startOutbound(
      ourDid: WhistleRepositoryImplFixture.whistleDid,
      peerDid: WhistleRepositoryImplFixture.threadDid,
      bundle: try await org.service.mintBundle(ourDid: org.did))
    let first = try await service.encrypt(
      ourDid: WhistleRepositoryImplFixture.whistleDid,
      peerDid: WhistleRepositoryImplFixture.threadDid,
      plaintext: RatchetWire.innerBytes(
        id: "m-1", type: RatchetPeer.chatType, body: "{}", createdTime: clock.currentTimeMillis))
    _ = try await org.receive(first, from: source)
    return RebindScene(
      service: service, directory: directory, asks: asks, org: org, next: next, source: source,
      clock: clock)
  }

  func conversation(_ id: String) async throws -> Conversation {
    ConversationMapper.toDomainModel(
      try #require(try await storage.conversations.getConversationById(id)))
  }

  func storedMessages() async throws -> [MessageRecord] {
    try await storage.database.read { db in
      try MessageRecord.fetchAll(db, sql: "SELECT * FROM messages ORDER BY rowid")
    }
  }

  /// The conversations whose queue the repository asked the message repository to flush, in order.
  func flushedConversations() -> [String] {
    messageRepository.calls.compactMap { call in
      guard case .flushWhistleQueue(let conversationId, _) = call else { return nil }
      return conversationId
    }
  }

  func acceptRecords() -> [(conversationId: String, body: JSONObject)] {
    whistleAttachments.calls.compactMap { call in
      guard case .storeFromAccept(let conversationId, let body) = call else { return nil }
      return (conversationId, body)
    }
  }

  func capturedConversation() throws -> Conversation {
    try #require(try capturedConversations().last)
  }

  func capturedConversations() throws -> [Conversation] {
    messageRepository.calls.compactMap { call in
      guard case .createConversation(let conversation) = call else { return nil }
      return conversation
    }
  }

  func capturedPackedEnvelope() throws -> String {
    try #require(try capturedPackedEnvelopes().last)
  }

  func capturedPackedEnvelopes() throws -> [String] {
    wire.sent.map(\.envelope)
  }

  func capturedNonce() throws -> String {
    try #require(
      try JSONObject(parsing: try capturedPackedEnvelope()).optJSONObject("body")?
        .opt("nonce")?.stringValue)
  }

  /// The nonce a pending record was stored under, for a path that fails before anything is
  /// packed.
  func capturedStoredNonce() throws -> String {
    let keys = navia.calls.compactMap { call -> String? in
      guard case .storeSecureData("pending_whistles", let key, _) = call,
        key != WhistleRepositoryImpl.pendingIndexKey
      else { return nil }
      return key
    }
    #expect(keys.count == 1)
    return try #require(keys.first)
  }

  /// The value written under `key` in the pending-whistle category.
  func capturedSecureWrite(_ key: String) throws -> String {
    try #require(
      navia.calls.compactMap { call -> String? in
        switch call {
        case .storeSecureData("pending_whistles", key, let value): value
        case .updateSecureData("pending_whistles", key, let value): value
        default: nil
        }
      }.last)
  }
}
