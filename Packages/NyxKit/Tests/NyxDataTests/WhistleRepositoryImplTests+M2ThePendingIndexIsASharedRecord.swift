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

/// The tests of `WhistleRepositoryImplTests` on m2: the pending index is a shared record; the pending record's own DIDs are never a thread DID; 2.0 accept: sender, thread DID, queue; close from the opener DID (F.1); r6: two whistles to one organisation.
extension WhistleRepositoryImplTests {
  // MARK: the pending index is a shared record

  @Test("should keep a newly stored nonce when a sweep runs at the same time")
  func keepsNonceDuringSweep() async throws {
    // Given a store that holds the *first* index read open until told to continue. That one
    // suspension pins the exact losing order: a sweep reads the list, a store appends to it, and
    // then the sweep writes back the list it computed before that nonce existed.
    let store = SecureStore([
      WhistleRepositoryImpl.pendingIndexKey: WhistleRepositoryImplFixture.indexPayload(
        (WhistleRepositoryImplFixture.expiredNonce, 0))
    ])
    store.parkFirstIndexRead()
    let navia = FakeNaviaRepository()
    navia.stub {
      $0.generateWhistleDID = { _, _ in .success(WhistleRepositoryImplFixture.whistleDid) }
      $0.packRouted = { _, _, _ in .success(WhistleRepositoryImplFixture.routedPacked) }
    }
    store.install(on: navia)
    let repository = repositoryWith(navia)

    // The accept sweeps; it parks inside its index read.
    let sweeping = Task {
      try await repository.handleWhistleAccept(
        messageJson: WhistleRepositoryImplFixture.acceptJson(nonce: "unrelated-nonce"))
    }
    try await store.parkedIndexReadStarted.wait()

    // Meanwhile the open stores its nonce and adds it to the index.
    let opening = Task { await Self.open(repository) }

    // Long enough for the open to store its record when nothing is holding it back; when the lock
    // is doing its job the open is still waiting on it here, which is the point.
    #expect(await !waitUntil(timeout: .milliseconds(300)) { store.keys.count > 1 })
    store.releaseParkedIndexRead()

    _ = await opening.value
    _ = try await sweeping.value

    // Then the expired record is gone and the stored nonce survived. A lost nonce is an accept
    // that can never be matched: the whistle stays PENDING forever with nothing to retry.
    let nonces = try WhistleRepositoryImplFixture.noncesIn(
      try #require(store.value(WhistleRepositoryImpl.pendingIndexKey)))
    let stored = store.keys.first { $0 != WhistleRepositoryImpl.pendingIndexKey }
    #expect(
      !nonces.contains(WhistleRepositoryImplFixture.expiredNonce), "The expired nonce was not swept"
    )
    #expect(nonces.contains(try #require(stored)), "The newly stored nonce was lost")
  }

  @Test("a cancelled open that waits for the index lock leaves no pending record behind")
  func cancelledIndexWaitLeavesNoRecord() async throws {
    // Given an open held inside the store of its pending record, the record already written
    let store = SecureStore()
    store.parkFirstRecordStore()
    let navia = FakeNaviaRepository()
    navia.stub {
      $0.generateWhistleDID = { _, _ in .success(WhistleRepositoryImplFixture.whistleDid) }
      $0.packRouted = { _, _, _ in .success(WhistleRepositoryImplFixture.routedPacked) }
    }
    store.install(on: navia)
    let repository = repositoryWith(navia)
    let opening = Task { await Self.open(repository) }
    try await store.recordStoreStarted.wait()
    #expect(store.keys.count == 1)

    // and an accept whose sweep holds the index lock, parked inside its index read
    store.parkNextIndexRead()
    let sweeping = Task {
      try await repository.handleWhistleAccept(
        messageJson: WhistleRepositoryImplFixture.acceptJson(nonce: "unrelated-nonce"))
    }
    try await store.parkedIndexReadStarted.wait()

    // When the open goes on to index its nonce, waits for the lock, and is cancelled there
    store.releaseRecordStore()
    try #require(await waitUntil { repository.pendingIndexLock.waiterCount == 1 })
    opening.cancel()
    let opened = await opening.value
    store.releaseParkedIndexRead()
    _ = try await sweeping.value

    // Then the caller has its cancellation, the record is gone with the DID's route, and nothing
    // is left that the index does not list
    #expect(opened.appError?.kind == .messageError)
    #expect(opened.appError?.cause is CancellationError)
    #expect(store.keys.allSatisfy { $0 == WhistleRepositoryImpl.pendingIndexKey })
    #expect(wire.retired.isEmpty && wire.sent.isEmpty)
    #expect(try await storage.conversations.getConversationsByType("WHISTLE").isEmpty)

    // and the lock is free: the next open indexes its record, and the sweep removes it at its TTL
    let conversationId = try #require(await Self.open(repository).successValue)
    let index = try #require(store.value(WhistleRepositoryImpl.pendingIndexKey))
    let nonce = try #require(try WhistleRepositoryImplFixture.noncesIn(index).first)
    #expect(store.value(nonce) != nil)
    #expect(try await conversation(conversationId).status == .pending)
    clock.advance(by: .milliseconds(WhistleRepositoryImpl.pendingWhistleTTLMillis + 1))
    _ = try await repository.linkedWhistles().map(\.whistleDid)
    #expect(store.value(nonce) == nil)
    #expect(
      try WhistleRepositoryImplFixture.noncesIn(
        try #require(store.value(WhistleRepositoryImpl.pendingIndexKey))
      )
      .isEmpty)
  }

  // MARK: The pending record's own DIDs are never a thread DID

  @Test("should drop an accept whose thread DID is the whistle DID itself")
  func dropsWhistleDidAsThread() async throws {
    // Given
    let row = try await givenPending()

    // When the organisation echoes our own DID back as its thread DID
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        threadDid: WhistleRepositoryImplFixture.whistleDid))

    // Then the source would otherwise become its own correspondent
    try await expectUntouched(row)
  }

  @Test("should drop an accept whose thread DID is the public opener DID")
  func dropsOpenerDidAsThread() async throws {
    // Given
    let row = try await givenPending()

    // When the accept names the DID every whistle to this organisation already shares
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        threadDid: WhistleRepositoryImplFixture.openerDid))

    // Then rebinding onto it would undo the entire point of the rebind
    try await expectUntouched(row)
  }

  // MARK: 2.0 accept: sender, thread DID, queue

  @Test("should drop an accept from a DID other than the pending opener DID")
  func dropsAcceptFromOtherSender() async throws {
    // Given a pending whistle opened to the opener DID
    let row = try await givenPending()

    // When somebody who learned the whistle DID and the nonce accepts from their own DID
    let result = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        from: WhistleRepositoryImplFixture.otherDid))

    // Then nothing is rebound and nothing is sent
    #expect(result == .unchanged)
    try await expectUntouched(row)
    #expect(flushedConversations().isEmpty)
  }

  @Test("should drop an accept that names no thread DID")
  func dropsAcceptWithoutThreadDid() async throws {
    let row = try await givenPending()

    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(threadDid: nil))

    try await expectUntouched(row)
    #expect(flushedConversations().isEmpty)
  }

  @Test("should drop an accept whose thread DID is not a well-formed peer DID 2")
  func dropsMalformedThreadDid() async throws {
    let row = try await givenPending()
    let tooLong = "did:peer:2.Ez6LS" + String(repeating: "a", count: 2_048)

    for bad in [
      "did:key:z6Mkabc", "did:peer:0z6Mkabc", "did:peer:2", "did:peer:2.Xz6LSabc",
      "did:peer:2.Ez6LS0OIl", "did:peer:2.Ez6LSabc xyz", "did:peer:2.Ez6LSabc\n", tooLong,
    ] {
      _ = try await repository.handleWhistleAccept(
        messageJson: WhistleRepositoryImplFixture.acceptJson(threadDid: bad))
    }

    try await expectUntouched(row)
    #expect(flushedConversations().isEmpty)
  }

  @Test("should bind the body's thread DID and flush the queue after activating")
  func bindsThreadDidThenFlushes() async throws {
    // Given a flush that notes the row and the pending record as they stand when it runs
    try await givenPending()
    let conversations = storage.conversations
    let secureStore = self.secureStore
    let atFlush = OSAllocatedUnfairLock<(row: ConversationRecord?, recordKept: Bool)?>(
      initialState: nil)
    messageRepository.stub {
      $0.flushWhistleQueue = { conversationId, _ in
        let row = try await conversations.getConversationById(conversationId)
        atFlush.withLock {
          $0 = (row, secureStore.value(WhistleRepositoryImplFixture.nonce) != nil)
        }
      }
    }

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        autoReply: WhistleRepositoryImplFixture.autoReply))

    // Then the rebind and the status come first, then the queue leaves for that thread DID, and
    // the record is deleted after it
    #expect(flushedConversations() == [WhistleRepositoryImplFixture.conversationId])
    let seen = try #require(atFlush.withLock { $0 })
    let flushed = ConversationMapper.toDomainModel(try #require(seen.row))
    #expect(flushed.status == .active)
    #expect(
      flushed.participants.filter { !$0.isCurrentUser }.map(\.userId) == [
        WhistleRepositoryImplFixture.threadDid
      ])
    #expect(seen.recordKept)
    #expect(secureStore.value(WhistleRepositoryImplFixture.nonce) == nil)
    // The auto reply is stored from the thread DID, not the opener DID
    #expect(try await storedMessages().map(\.senderId) == [WhistleRepositoryImplFixture.threadDid])
  }

  @Test("should not flush for an accept that was dropped")
  func noFlushForDroppedAccept() async throws {
    // Given an accept whose sender is not the opener DID
    try await givenPending()

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        from: WhistleRepositoryImplFixture.otherDid))

    // Then
    #expect(flushedConversations().isEmpty)
  }

  @Test(
    "should flush the queue for a redelivered accept of an active whistle, then delete the record")
  func redeliveredAcceptFlushesTheQueue() async throws {
    // Given a whistle the first delivery activated and rebound, then died before its flush, so
    // the pending record is still on file
    try await givenPending(status: .active)

    // When the accept comes again
    let result = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    // Then the queue leaves for the thread DID once, the record is gone, and nothing else changed
    #expect(flushedConversations() == [WhistleRepositoryImplFixture.conversationId])
    #expect(secureStore.value(WhistleRepositoryImplFixture.nonce) == nil)
    #expect(result == .unchanged)
  }

  @Test("a redelivered accept of a whistle the first one activated finds its auto reply stored")
  func redeliveredAcceptFindsTheAutoReply() async throws {
    // Given the first delivery committed the status and the auto reply together, flushed, and died
    // before it deleted the record
    try await givenPending()
    let first = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        autoReply: WhistleRepositoryImplFixture.autoReply))
    try putPendingRecord()
    #expect(secureStore.value(WhistleRepositoryImplFixture.nonce) != nil)

    // When the accept comes again
    let second = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        autoReply: WhistleRepositoryImplFixture.autoReply))

    // Then the reply is there once, the queue left again, and the record is gone
    #expect(first == .applied(isMuted: false, isHidden: false))
    #expect(second == .unchanged)
    #expect(try await storedMessages().map(\.content) == [WhistleRepositoryImplFixture.autoReply])
    #expect(
      flushedConversations() == [
        WhistleRepositoryImplFixture.conversationId, WhistleRepositoryImplFixture.conversationId,
      ])
    #expect(secureStore.value(WhistleRepositoryImplFixture.nonce) == nil)
  }

  @Test("a queue that cannot be flushed on a redelivered accept still deletes the record")
  func redeliveredAcceptFlushFailureDeletesTheRecord() async throws {
    // Given the same state, and a flush that fails
    try await givenPending(status: .active)
    messageRepository.stub { $0.flushWhistleQueue = { _, _ in throw TestFailure("pack failed") } }

    // When
    let result = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    // Then the rows are left to the outbox, as on the first delivery
    #expect(secureStore.value(WhistleRepositoryImplFixture.nonce) == nil)
    #expect(result == .unchanged)
  }

  @Test("should drop an accept naming the mediator's own DIDs as the thread DID")
  func dropsServerDidsAsThread() async throws {
    let row = try await givenPending()
    mediatorDids.did = "did:peer:2.Ez6LSserver"

    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        threadDid: WhistleRepositoryImplFixture.mediatorDid))
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(threadDid: "did:peer:2.Ez6LSserver"))

    try await expectUntouched(row)
    #expect(flushedConversations().isEmpty)
  }

  @Test("should close locally and send nothing when the source closes a pending whistle")
  func closesPendingLocally() async throws {
    // Given a PENDING whistle
    try await givenPending()

    // When
    let result = await repository.closeWhistle(
      conversationId: WhistleRepositoryImplFixture.conversationId, reason: .sourceLeft)

    // Then nothing is packed to the opener DID, and the record stays for the accept to find
    #expect(result.successValue != nil)
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .closed)
    #expect(wire.sent.isEmpty)
    #expect(wire.sent.isEmpty)
    #expect(secureStore.value(WhistleRepositoryImplFixture.nonce) != nil)
  }

  @Test("should tell the thread about a local close when the accept arrives late")
  func tellsThreadAboutLocalClose() async throws {
    // Given a whistle the source closed while PENDING
    let row = try await givenPending(status: .closed)

    // When a valid accept arrives
    let result = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    // Then the close goes from the whistle DID to the thread DID, and the whistle stays closed
    #expect(result == .unchanged)
    let envelope = try JSONObject(parsing: try capturedPackedEnvelope())
    #expect(envelope.optString("type") == "https://didcomm.org/navia-whistle/1.0/close")
    #expect(envelope.optString("from") == WhistleRepositoryImplFixture.whistleDid)
    #expect(envelope.optJSONArray("to")?.optString(0) == WhistleRepositoryImplFixture.threadDid)
    #expect(!wire.sent.isEmpty)
    try await expectUntouched(row)
    #expect(flushedConversations().isEmpty)
    #expect(secureStore.value(WhistleRepositoryImplFixture.nonce) == nil)
    #expect(wire.retired == [WhistleRepositoryImplFixture.whistleDid])
  }

  @Test("should keep the pending record when the close of a late accept cannot be sent")
  func keepsRecordWhenLateCloseFails() async throws {
    try await givenPending(status: .closed)
    wire.answer = .failed(reason: "socket dropped")

    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    #expect(secureStore.value(WhistleRepositoryImplFixture.nonce) != nil)
    #expect(wire.retired.isEmpty)
  }

  @Test("should send nothing for a late accept of a whistle that the organisation closed")
  func sendsNothingForOrganisationClosedWhistle() async throws {
    // Given a closed whistle with no pending record: the organisation's close removed it
    try await storage.conversations.insertConversation(
      WhistleRepositoryImplFixture.pendingEntity(status: .closed))

    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    #expect(wire.sent.isEmpty)
  }

  @Test("should not let an accept reopen a closed whistle")
  func acceptDoesNotReopen() async throws {
    let row = try await givenPending(status: .closed)

    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    try await expectUntouched(row)
  }

  @Test(
    "should honor a close from the opener DID after an earlier whistle to the organisation closed while pending"
  )
  func honorsOpenerCloseAfterEarlierClosedWhistle() async throws {
    // Given an older whistle, CLOSED, whose participant is still the opener DID, so the routing
    // query matches it for the opener DID, and a newer one still PENDING
    let older = WhistleRepositoryImplFixture.pendingEntity(
      conversationId: WhistleRepositoryImplFixture.secondConversationId,
      whistleDid: WhistleRepositoryImplFixture.secondWhistleDid,
      status: .closed)
    try await storage.insert(older, WhistleRepositoryImplFixture.pendingEntity())

    // When the gateway closes the newer one from the opener DID
    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.openerCloseJson())

    // Then it is closed
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .closed)
  }

  @Test("should delete the pending record of a whistle the opener DID closed")
  func deletesPendingRecordOnOpenerClose() async throws {
    // Given a pending record for it
    try await givenPending()
    givenPendingIndex((WhistleRepositoryImplFixture.nonce, clock.currentTimeMillis))

    // When
    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.openerCloseJson())

    // Then its DID is not re-advertised after the closing advertise
    #expect(secureStore.value(WhistleRepositoryImplFixture.nonce) == nil)
    #expect(
      try WhistleRepositoryImplFixture.noncesIn(
        try #require(secureStore.value(WhistleRepositoryImpl.pendingIndexKey))
      )
      .isEmpty)
  }

  // MARK: Close from the opener DID (F.1)

  @Test("should close a pending whistle on a close from its opener DID")
  func closesPendingOnOpenerClose() async throws {
    // Given a PENDING whistle still bound to the opener DID
    try await givenPending()

    // When the opener DID names this whistle by `to` and by organisation
    let result = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.openerCloseJson(
        note: WhistleRepositoryImplFixture.closeNote))

    // Then it is closed, the closing advertise goes out, and the note is stored as the
    // organisation's
    #expect(result == .applied(isMuted: false, isHidden: false))
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .closed)
    #expect(wire.retired == [WhistleRepositoryImplFixture.whistleDid])
    let stored = try await storedMessages()
    #expect(stored.map(\.content) == [WhistleRepositoryImplFixture.closeNote])
    #expect(stored.map(\.senderId) == [WhistleRepositoryImplFixture.openerDid])
  }

  @Test(
    """
    should close an active whistle on a close from the directory opener DID naming its thread
    """)
  func closesActiveOnOpenerClose() async throws {
    try await givenActiveThread()
    cacheDirectory()

    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.openerCloseJson())

    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .closed)
  }

  @Test("should ignore a close from a DID that is not the opener of that whistle")
  func ignoresCloseFromOtherDid() async throws {
    cacheDirectory()
    let pending = try await givenPending()
    let active = WhistleRepositoryImplFixture.pendingEntity(
      conversationId: WhistleRepositoryImplFixture.secondConversationId,
      whistleDid: WhistleRepositoryImplFixture.secondWhistleDid,
      peerDid: WhistleRepositoryImplFixture.threadDid, status: .active)
    try await storage.conversations.insertConversation(active)

    // A pending whistle: the sender is not the DID the open went to
    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.openerCloseJson(
        from: WhistleRepositoryImplFixture.otherDid))
    // An active whistle: the sender is not the directory's DID for the organisation
    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.openerCloseJson(
        from: WhistleRepositoryImplFixture.otherDid,
        to: WhistleRepositoryImplFixture.secondWhistleDid))

    try await expectUntouched(pending)
    try await expectUntouched(active)
    #expect(try await storedMessages().isEmpty)
  }

  @Test(
    "should ignore an opener close with a wrong organisation, a missing or foreign thread DID, or a closed whistle"
  )
  func ignoresMalformedOpenerCloses() async throws {
    let pending = try await givenPending()
    let active = WhistleRepositoryImplFixture.pendingEntity(
      conversationId: WhistleRepositoryImplFixture.secondConversationId,
      whistleDid: WhistleRepositoryImplFixture.secondWhistleDid,
      peerDid: WhistleRepositoryImplFixture.threadDid, status: .active)
    try await storage.conversations.insertConversation(active)

    for json in [
      WhistleRepositoryImplFixture.openerCloseJson(orgId: "org_other"),
      WhistleRepositoryImplFixture.openerCloseJson(orgId: nil),
      WhistleRepositoryImplFixture.openerCloseJson(threadDid: nil),
      WhistleRepositoryImplFixture.openerCloseJson(threadDid: "did:key:z6Mkabc"),
      // An active whistle bound to the thread DID, closed by a frame naming another thread
      WhistleRepositoryImplFixture.openerCloseJson(
        to: WhistleRepositoryImplFixture.secondWhistleDid, threadDid: "did:peer:2.Ez6LSother"),
    ] {
      _ = try await repository.handleWhistleClose(messageJson: json)
    }

    try await expectUntouched(pending)
    try await expectUntouched(active)
  }

  @Test("should ignore an opener close for a whistle that is already closed")
  func ignoresOpenerCloseForClosedWhistle() async throws {
    let closed = try await givenPending(status: .closed)

    let result = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.openerCloseJson())

    #expect(result == .unchanged)
    try await expectUntouched(closed)
    #expect(wire.retired.isEmpty)
  }

  @Test("should drop an opener close of an active whistle when no directory is cached")
  func dropsOpenerCloseWithoutCachedDirectory() async throws {
    // Given an active whistle and a close from the opener DID naming its bound thread, with no
    // cached directory to vouch for the sender
    let active = try await givenActiveThread()

    // When
    let result = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.openerCloseJson())

    // Then no answer is no proof of the sender: the whistle stays as it was
    #expect(result == .unchanged)
    try await expectUntouched(active)
    #expect(wire.retired.isEmpty)
    #expect(try await storedMessages().isEmpty)
  }

  @Test("should apply an opener close of an active whistle after the directory has expired")
  func appliesOpenerCloseWhenDirectoryExpired() async throws {
    // Given an active whistle, the cached directory listing the opener DID, and a live fetch that
    // refuses with an expired document
    try await givenActiveThread()
    cacheDirectory()
    answerOrganization(.error(.directoryExpired()))

    // When
    let result = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.openerCloseJson())

    // Then an open thread never waits on the directory's freshness
    #expect(result == .applied(isMuted: false, isHidden: false))
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .closed)
  }

  @Test("should not ask the directory when an opener close does not name the bound thread")
  func doesNotAskDirectoryForForeignThread() async throws {
    try await givenActiveThread()
    orgDirectory.stub {
      $0.observeDirectory = {
        Issue.record("the directory was asked")
        return WhistleRepositoryImplFixture.cachedDirectory()
      }
    }

    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.openerCloseJson(threadDid: "did:peer:2.Ez6LSother"))

    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .active)
  }

  // MARK: R6: two whistles to one organisation

  @Test("should keep two whistles to the same organisation in separate conversations")
  func keepsTwoWhistlesSeparate() async throws {
    // Given two opens to the same organisation, each minting its own DID
    let minted = OSAllocatedUnfairLock(initialState: [
      WhistleRepositoryImplFixture.whistleDid, WhistleRepositoryImplFixture.secondWhistleDid,
    ])
    navia.stub {
      $0.generateWhistleDID = { _, _ in .success(minted.withLock { $0.removeFirst() }) }
    }

    // When
    let first = await open(firstMessage: "First report")
    let second = await open(firstMessage: "Second, unrelated report")

    // Then two conversations, two whistle DIDs, two nonces: nothing links them for the
    // organisation, and nothing collapses them locally
    let conversations = try capturedConversations()
    #expect(conversations.count == 2)
    #expect(try #require(first.successValue) != (try #require(second.successValue)))
    #expect(
      conversations.map { $0.participants.filter(\.isCurrentUser).map(\.userId) }
        == [
          [WhistleRepositoryImplFixture.whistleDid],
          [WhistleRepositoryImplFixture.secondWhistleDid],
        ])

    let nonces = navia.calls.compactMap { call -> String? in
      guard case .storeSecureData("pending_whistles", let key, _) = call,
        key != WhistleRepositoryImpl.pendingIndexKey
      else { return nil }
      return key
    }
    #expect(Set(nonces).count == 2)

    // Both share the organisation's public opener DID until each is accepted, which is exactly
    // why the accept is matched on the nonce and never on that DID.
    #expect(
      conversations.map { $0.participants.filter { !$0.isCurrentUser }.map(\.userId) }
        == [[WhistleRepositoryImplFixture.openerDid], [WhistleRepositoryImplFixture.openerDid]])
  }

  @Test("should rebind only the whistle the accept names when two are pending")
  func rebindsOnlyNamedWhistle() async throws {
    // Given two pending whistles to the same organisation, and an accept for the second
    let first = try await givenPending()
    try await givenPending(
      nonce: WhistleRepositoryImplFixture.secondNonce,
      whistleDid: WhistleRepositoryImplFixture.secondWhistleDid,
      conversationId: WhistleRepositoryImplFixture.secondConversationId)

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        nonce: WhistleRepositoryImplFixture.secondNonce,
        recipient: WhistleRepositoryImplFixture.secondWhistleDid))

    // Then
    #expect(
      try await conversation(WhistleRepositoryImplFixture.secondConversationId).status == .active)
    try await expectUntouched(first)
  }
}
