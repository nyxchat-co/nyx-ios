import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// The outbox half of `MessageRepositoryImpl`: ported from nyx-android's
/// `MessageRepositoryImplOutboxTest`.
///
/// A resend has to be indistinguishable from the original send on the wire, same id and same
/// envelope, because the recipient files messages by id. A resend that picked a new id would land
/// as a second copy of a message the peer may already have.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplOutboxTests {
  static let directId = "direct-conversation-1"
  static let groupId = "group-conversation-1"
  static let messageId = "message-uuid-1"
  static let ourDid = "did:key:zOurPairwise000000000"
  static let bobDid = "did:key:zBobPairwise000000000"
  static let content = "zdravo"
  static let sentAt: Int64 = 1_000

  let harness: MessageHarness

  init() async throws {
    harness = try MessageHarness()
    try await harness.db.insert(
      conversationRecord(
        id: Self.directId, name: "Bob",
        participants: [
          participant(Self.ourDid, "Alice", isCurrentUser: true),
          participant(Self.bobDid, "Bob", isCurrentUser: false),
        ]))
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  @Test("should store the messages of a share first and send each once when asked")
  func storesThenSends() async throws {
    let note = try await repository.getOrCreateNoteToSelf()
    let messages = [
      message("direct", in: Self.directId, from: Self.ourDid, content: Self.content),
      message("noted", in: note.id, from: Conversation.noteToSelfUserId, content: Self.content),
    ]

    let stored = try await repository.storeForSending(messages)

    #expect(stored.map(\.status) == [.sending, .sent])
    #expect(try await harness.db.status(of: "direct") == MessageStatus.sending.rawValue)
    #expect(harness.navia.chatPacks.isEmpty, "nothing leaves before it is asked")

    #expect(try await repository.sendStored(messageId: "direct")?.status == .sent)
    #expect(try await repository.sendStored(messageId: "direct") == nil)
    #expect(try await repository.sendStored(messageId: "noted") == nil)
    #expect(harness.navia.chatPacks.map(\.id) == ["direct"])
  }

  @Test("should replay a failed message under its original id and settle it SENT")
  func replayUnderTheOriginalId() async throws {
    // Given
    try await givenStoredFailedMessage()

    // When
    let result = try await repository.resendMessage(messageId: Self.messageId)

    // Then same id, same body, same recipient as the original attempt
    #expect(result?.status == .sent)
    #expect(result?.id == Self.messageId)
    let pack = try #require(harness.navia.chatPacks.first)
    #expect(harness.navia.chatPacks.count == 1)
    #expect(pack.from == Self.ourDid && pack.to == Self.bobDid)
    #expect(pack.id == Self.messageId)
    #expect(pack.body == Self.content)
    #expect(harness.sentMessages == ["packed"])
  }

  @Test("should replay a stored message that carries U+0000 without it")
  func replayWithoutNul() async throws {
    // Given a row written before the app removed U+0000 from outgoing text
    // (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet")
    try await harness.db.store(failedMessage(content: "zdr\u{0000}avo\u{0000}"))

    // When
    _ = try await repository.resendMessage(messageId: Self.messageId)

    // Then the replay goes out clean, under the original id
    let pack = try #require(harness.navia.chatPacks.first)
    #expect(pack.id == Self.messageId)
    #expect(pack.body == Self.content)
  }

  @Test("should settle a stored message FAILED, not throw, when a step after the store fails")
  func settleWhenAStepAfterTheStoreFails() async throws {
    // Given the conversation cannot take its new timestamp, which comes after the insert
    try await harness.db.execute(
      """
      CREATE TRIGGER test_refuse_timestamp BEFORE UPDATE OF timestamp ON conversations
      BEGIN SELECT RAISE(ABORT, 'disk full'); END
      """)

    // When
    let result = try await repository.sendMessage(
      message(Self.messageId, in: Self.directId, from: Self.ourDid, at: Self.sentAt))

    // Then the caller gets the message back, and the row is there to resend: a throw would have
    // the composer restore the draft for a message that is stored
    #expect(result.status == .failed)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.failed.rawValue)
    #expect(harness.navia.chatPacks.isEmpty)
  }

  @Test("should claim a replayed message from FAILED into SENDING on its way out")
  func claimFromFailedIntoSending() async throws {
    // Given
    try await givenStoredFailedMessage()
    try await harness.db.logWrites()

    // When
    _ = try await repository.resendMessage(messageId: Self.messageId)

    // Then the bubble shows the attempt while it is in flight, and every status write on the way
    // is a compare-and-set: the claim, then the settle, and nothing else
    #expect(
      try await harness.db.writes() == [
        "status \(Self.messageId) FAILED>SENDING", "status \(Self.messageId) SENDING>SENT",
      ])
  }

  @Test("should settle a resend cancelled while it claims the row")
  func settleAResendCancelledAtItsClaim() async throws {
    // Given the chat closes at the instant the claim commits: the task is cancelled right after
    // FAILED>SENDING reaches the database, before the store hands the claim back
    try await givenStoredFailedMessage()
    try await harness.db.logWrites()
    let resendTask = OSAllocatedUnfairLock<Task<Message?, any Error>?>(initialState: nil)
    try await harness.db.onceCommitted(changing: "messages") {
      resendTask.withLock { $0 }?.cancel()
    }
    let (start, started) = AsyncStream<Void>.makeStream()
    let task = Task { [repository] in
      for await _ in start {}
      return try await repository.resendMessage(messageId: Self.messageId)
    }
    resendTask.withLock { $0 = task }

    // When
    started.finish()
    let resend = await task.result

    // Then the claim committed, the row is settled on the way out and nothing reaches the wire
    #expect(throws: CancellationError.self) { try resend.get() }
    #expect(
      try await harness.db.writes() == [
        "status \(Self.messageId) FAILED>SENDING", "status \(Self.messageId) SENDING>FAILED",
      ])
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.failed.rawValue)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("should leave a replayed message FAILED when the socket is down")
  func leaveAReplayFailedWhenTheSocketIsDown() async throws {
    // Given a socket that is still down when the bounded wait for it runs out
    try await givenStoredFailedMessage()
    harness.socket.connected = false
    try await harness.db.logWrites()

    // When
    let result = try await repository.resendMessage(messageId: Self.messageId)

    // Then
    #expect(result?.status == .failed)
    #expect(
      try await harness.db.writes() == [
        "status \(Self.messageId) FAILED>SENDING", "status \(Self.messageId) SENDING>FAILED",
      ])
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  // MARK: - A socket that is re-authenticating

  @Test("should wait for a re-authenticating socket and then send a 1-1 message")
  func waitForAReauthenticatingSocket() async throws {
    // Given a direct chat whose socket is between the drop and the ACK of its new AUTH
    try await harness.db.logWrites()
    let socketBack = TestGate()
    harness.socket.stub {
      $0.awaitConnected = { _ in
        try await socketBack.wait()
        return true
      }
    }

    // When the user sends
    let sending = Task { [repository] in try await repository.sendMessage(outgoingMessage()) }
    try #require(await waitUntil { harness.connectionWaits.count == 1 })

    // Then nothing is packed or settled while the socket comes back: the row stays SENDING
    #expect(harness.navia.packs.isEmpty)
    #expect(!(try await harness.db.writes()).contains { $0.hasPrefix("status ") })
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sending.rawValue)

    // When the socket authenticates
    socketBack.open()

    // Then the message goes out on this same attempt, never passing through FAILED
    #expect(try await sending.value.status == .sent)
    #expect(harness.connectionWaits == [AppConstants.WebSocket.sendWaitForAuth.wholeMilliseconds])
    #expect(harness.sentMessages == ["packed"])
    #expect(
      try await harness.db.writes().filter { $0.hasPrefix("status ") } == [
        "status \(Self.messageId) SENDING>SENT"
      ])
  }

  @Test(
    "should keep a message written offline SENDING, then replay it from SENDING when a connection authenticates"
  )
  func holdAMessageWrittenOffline() async throws {
    // Given a socket that is still down when the bounded wait runs out
    harness.socket.connected = false
    harness.socket.stub { $0.awaitConnected = { _ in false } }
    try await harness.db.logWrites()

    // When
    let result = try await repository.sendMessage(outgoingMessage())

    // Then the row stays SENDING, the dimmed bubble, and nothing is packed for a socket that
    // cannot carry it
    #expect(result.status == .sending)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sending.rawValue)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)

    // When a connection authenticates and the outbox reads what was held
    harness.socket.connected = true
    harness.socket.stub { $0.awaitConnected = { _ in true } }
    #expect(try await repository.heldOfflineMessages().map(\.id) == [Self.messageId])
    #expect(try await repository.getFailedMessages().isEmpty)

    // Then it goes out under its original id, and never passed through FAILED
    #expect(try await repository.resendHeld(messageId: Self.messageId)?.status == .sent)
    #expect(harness.sentMessages == ["packed"])
    #expect(!(try await harness.db.writes()).contains { $0.hasSuffix(">FAILED") })
    #expect(try await repository.heldOfflineMessages().isEmpty)
  }

  @Test("should hold a group message SENDING for the connection when the socket stays down")
  func holdAGroupMessage() async throws {
    // Given a group and a socket that is still down when the bounded wait runs out
    try await harness.db.insert(
      conversationRecord(
        id: Self.groupId, type: .group, name: "Projekat",
        participants: [
          participant(Self.ourDid, "Alice", isCurrentUser: true),
          participant(Self.bobDid, "Bob", isCurrentUser: false),
        ]))
    harness.groups.stub {
      $0.getOurGroupDid = { _ in Self.ourDid }
      $0.getOtherMemberDids = { _ in ["did:key:zBobGroup00000000000"] }
    }
    harness.socket.connected = false
    harness.socket.stub { $0.awaitConnected = { _ in false } }

    // When
    let result = try await repository.sendMessage(
      message(Self.messageId, in: Self.groupId, from: Self.ourDid, content: Self.content, at: 1_000)
    )

    // Then it stays SENDING with nothing packed, and the outbox gets it on the connection
    #expect(result.status == .sending)
    #expect(harness.navia.packs.isEmpty)
    #expect(try await repository.heldOfflineMessages().map(\.id) == [Self.messageId])
  }

  @Test("should leave a held row the user cancelled out of the outbox")
  func leaveACancelledHeldRowOut() async throws {
    // Given a held message
    try await holdOne()

    // When the row is cancelled or settled meanwhile
    _ = try await harness.db.messages.transitionStatus(
      messageId: Self.messageId, from: [MessageStatus.sending.rawValue],
      to: MessageStatus.delivered.rawValue)

    // Then it drops out of the held list, and does not come back
    #expect(try await repository.heldOfflineMessages().isEmpty)
    #expect(try await repository.heldOfflineMessages().isEmpty)
  }

  @Test("should not offer a held row another attempt is sending")
  func notOfferAHeldRowBeingSent() async throws {
    // Given a held message, and another attempt that takes the row and waits for the socket
    try await holdOne()
    let socketBack = TestGate()
    harness.socket.stub {
      $0.awaitConnected = { _ in
        try await socketBack.wait()
        return true
      }
    }
    let attempt = Task { [repository] in
      try await repository.resendHeld(messageId: Self.messageId)
    }
    try #require(await waitUntil { harness.connectionWaits.count == 2 })

    // Then the outbox leaves it to that attempt
    #expect(try await repository.heldOfflineMessages().isEmpty)

    // When the attempt ends with the row sent, a later read drops the hold
    socketBack.open()
    _ = try await attempt.value
    #expect(try await repository.heldOfflineMessages().isEmpty)
  }

  @Test("should settle a first send FAILED when the socket came back as its wait ended")
  func failWhenTheSocketCameBack() async throws {
    // Given a socket that authenticated just after the bounded wait gave up: no sweep is coming
    // for a hold
    harness.socket.stub { $0.awaitConnected = { _ in false } }

    // When
    let result = try await repository.sendMessage(outgoingMessage())

    // Then the row goes to the outbox as FAILED, which sweeps it on its own, and nothing is held
    #expect(result.status == .failed)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.failed.rawValue)
    #expect(try await repository.heldOfflineMessages().isEmpty)
  }

  @Test("should hold the next message written offline at once, with no second wait for the socket")
  func holdTheNextOneAtOnce() async throws {
    // Given a first message held for the connection
    try await holdOne()
    #expect(harness.connectionWaits.count == 1)

    // When a second one is written after it, the socket still down
    let second = try await repository.sendMessage(
      message("message-uuid-2", in: Self.directId, from: Self.ourDid, content: "dva", at: 2_000))

    // Then it is held too, with no second wait and nothing sent ahead of the first
    #expect(second.status == .sending)
    #expect(harness.connectionWaits.count == 1)
    #expect(harness.sentMessages.isEmpty)
    #expect(
      try await repository.heldOfflineMessages().map(\.id) == [Self.messageId, "message-uuid-2"])
  }

  @Test("should leave a held row to its replay when the stale sweep runs")
  func staleSweepLeavesAHeldRow() async throws {
    // Given a held message, and a sweep that finds its SENDING row stale
    try await holdOne()
    try await harness.db.logWrites()

    // When
    let settled = try await repository.failStaleSendingMessages(olderThan: .max)

    // Then it is still the outbox's to replay from SENDING, and never reads FAILED on the way
    #expect(settled == 0)
    #expect(try await repository.heldOfflineMessages().map(\.id) == [Self.messageId])

    // When the user writes again before the replay, the socket still down
    let second = try await repository.sendMessage(
      message("message-uuid-2", in: Self.directId, from: Self.ourDid, content: "dva", at: 2_000))

    // Then it is held behind the first one
    #expect(second.status == .sending)
    #expect(!(try await harness.db.writes()).contains { $0.hasSuffix(">FAILED") })
    #expect(
      try await repository.heldOfflineMessages().map(\.id) == [Self.messageId, "message-uuid-2"])
  }

  @Test("should keep a row held when the replay is cancelled before it claims the row")
  func keepTheHoldWhenTheReplayIsCancelledBeforeTheClaim() async throws {
    // Given a held message and a replay cancelled before its first read of the row
    try await holdOne()
    let (start, started) = AsyncStream<Void>.makeStream()
    let replay = Task { [repository] in
      for await _ in start {}
      return try await repository.resendHeld(messageId: Self.messageId)
    }
    replay.cancel()
    started.finish()

    // When
    let result = await replay.result

    // Then the row was not claimed, and the next sweep still finds it held
    #expect(throws: CancellationError.self) { try result.get() }
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sending.rawValue)
    #expect(try await repository.heldOfflineMessages().map(\.id) == [Self.messageId])
  }

  @Test("should send a replay back to FAILED when the socket drops under it")
  func replayGoesBackToFailed() async throws {
    // Given a FAILED row the outbox replays while the socket is down
    try await givenStoredFailedMessage()
    harness.socket.connected = false
    harness.socket.stub { $0.awaitConnected = { _ in false } }

    let result = try await repository.resendMessage(messageId: Self.messageId)

    // Then it is FAILED again, not held: nothing would release it
    #expect(result?.status == .failed)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.failed.rawValue)
    #expect(try await repository.heldOfflineMessages().isEmpty)
  }

  @Test("should keep a message that waits for the socket out of the stale sweep")
  func keepAWaitingMessageOutOfTheSweep() async throws {
    // Given a send waiting for the socket, and a sweep that finds its SENDING row
    let socketBack = TestGate()
    harness.socket.stub {
      $0.awaitConnected = { _ in
        try await socketBack.wait()
        return true
      }
    }
    let sending = Task { [repository] in try await repository.sendMessage(outgoingMessage()) }
    try #require(await waitUntil { harness.connectionWaits.count == 1 })

    // When the sweep runs during the wait
    let settled = try await repository.failStaleSendingMessages(olderThan: .max)

    // Then the waiting row is in flight and left alone, so the outbox cannot send it twice
    #expect(settled == 0)
    socketBack.open()
    #expect(try await sending.value.status == .sent)
    #expect(harness.sentMessages == ["packed"])
  }

  @Test("should leave the conversation timestamp alone when replaying")
  func leaveTheTimestampAloneWhenReplaying() async throws {
    // Given a replayed backlog must not reshuffle the chat list
    try await givenStoredFailedMessage()
    try await harness.db.logWrites()

    // When
    _ = try await repository.resendMessage(messageId: Self.messageId)

    // Then
    #expect(!(try await harness.db.writes()).contains { $0.hasPrefix("timestamp ") })
  }

  @Test("should report nothing for a message that is no longer stored")
  func nothingForAMessageNoLongerStored() async throws {
    // When
    let result = try await repository.resendMessage(messageId: Self.messageId)

    // Then
    #expect(result == nil)
    #expect(harness.navia.packs.isEmpty)
  }

  @Test("should fan a replayed group message out to every member under the original id")
  func fanAReplayedGroupMessageOut() async throws {
    // Given a group of four; a resend has to reach the three who never got it
    try await harness.db.insert(
      conversationRecord(
        id: Self.groupId, type: .group, name: "Projekat",
        participants: [
          participant(Self.ourDid, "Alice", isCurrentUser: true),
          participant(Self.bobDid, "Bob", isCurrentUser: false),
        ]))
    try await harness.db.store(failedMessage(conversationId: Self.groupId))
    harness.groups.stub {
      $0.getOurGroupDid = { _ in Self.ourDid }
      $0.getOtherMemberDids = { _ in
        [
          "did:key:zBobGroup00000000000", "did:key:zCarolGroup0000000000",
          "did:key:zDavidGroup0000000000",
        ]
      }
    }

    // When
    let result = try await repository.resendMessage(messageId: Self.messageId)

    // Then one encryption per recipient, all under the id the members already know
    #expect(result?.status == .sent)
    #expect(harness.navia.chatPacks.count == 3)
    #expect(harness.navia.chatPacks.allSatisfy { $0.id == Self.messageId })
    #expect(harness.sentMessages == ["packed", "packed", "packed"])
  }

  @Test("should settle a cancelled resend as FAILED rather than stranding it in SENDING")
  func settleACancelledResendFailed() async throws {
    // Given the socket write is interrupted, as it is when a reconnect cancels the sweep
    try await givenStoredFailedMessage()
    harness.socket.stub { $0.sendRouted = { _ in throw CancellationError() } }

    // When
    await #expect(throws: CancellationError.self) {
      try await repository.resendMessage(messageId: Self.messageId)
    }

    // Then the row is settled on the way out. Nothing else revisits a SENDING row, so leaving it
    // there hides the message from the outbox and spins in the chat forever.
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.failed.rawValue)
  }

  @Test("should settle rows stranded in SENDING")
  func settleRowsStrandedInSending() async throws {
    // Given
    try await harness.db.store(failedMessage(id: "stranded-1", timestamp: 500, status: .sending))
    try await harness.db.store(failedMessage(id: "stranded-2", timestamp: 500, status: .sending))

    // When
    let settled = try await repository.failStaleSendingMessages(olderThan: 1_000)

    // Then
    #expect(settled == 2)
    #expect(try await harness.db.status(of: "stranded-1") == MessageStatus.failed.rawValue)
    #expect(try await harness.db.status(of: "stranded-2") == MessageStatus.failed.rawValue)
  }

  @Test("a reconcile of some chats only leaves the stranded rows of the others")
  func settlesOnlyTheChatsAsked() async throws {
    try await harness.db.store(failedMessage(id: "stranded-1", timestamp: 500, status: .sending))

    #expect(
      try await repository.failStaleSendingMessages(olderThan: 1_000) { _ in false } == 0)
    #expect(try await harness.db.status(of: "stranded-1") == MessageStatus.sending.rawValue)
    let chat = try #require(try await harness.db.messages.getMessageById("stranded-1"))
      .conversationId
    #expect(
      try await repository.failStaleSendingMessages(olderThan: 1_000) { $0 == chat } == 1)
  }

  @Test("should not count a stranded row a receipt already delivered")
  func notCountARowAReceiptDelivered() async throws {
    // Given a receipt moves stranded-2 to DELIVERED after the stale query read it
    try await harness.db.store(failedMessage(id: "stranded-1", timestamp: 500, status: .sending))
    try await harness.db.store(failedMessage(id: "stranded-2", timestamp: 500, status: .sending))
    harness.attachments.stub {
      $0.staleState = { [repository] messageId in
        if messageId == "stranded-2" {
          _ = try await repository.markDelivered(messageId: messageId)
        }
        return .none
      }
    }

    // When
    let settled = try await repository.failStaleSendingMessages(olderThan: 1_000)

    // Then only the row that actually moved counts, and the delivered one keeps its status
    #expect(settled == 1)
    #expect(try await harness.db.status(of: "stranded-2") == MessageStatus.delivered.rawValue)
  }

  @Test("should leave a send this process is still running alone")
  func leaveASendStillRunningAlone() async throws {
    // Given a resend of an old message. Its timestamp is the original write time, so the stale
    // query matches it the moment it starts.
    try await givenStoredFailedMessage()
    let settledWhileInFlight = OSAllocatedUnfairLock(initialState: -1)
    harness.socket.stub {
      $0.sendRouted = { [repository] _ in
        let settled = try await repository.failStaleSendingMessages(olderThan: currentTimeMillis())
        settledWhileInFlight.withLock { $0 = settled }
      }
    }

    // When
    let result = try await repository.resendMessage(messageId: Self.messageId)

    // Then settling it mid-flight would hand the outbox a message that is still on the wire
    #expect(settledWhileInFlight.withLock { $0 } == 0)
    #expect(result?.status == .sent)
  }

  @Test("should hand back failed messages oldest first")
  func failedMessagesOldestFirst() async throws {
    // Given the store's query is newest first
    try await harness.db.store(failedMessage(id: "newest", timestamp: 3_000))
    try await harness.db.store(failedMessage(id: "middle", timestamp: 2_000))
    try await harness.db.store(failedMessage(id: "oldest", timestamp: 1_000))

    // When
    let failed = try await repository.getFailedMessages()

    // Then the outbox replays in the order the user wrote them
    #expect(failed.map(\.id) == ["oldest", "middle", "newest"])
  }

  // MARK: - Helpers

  /// A new 1:1 message, as the send use case hands it over.
  private func outgoingMessage() -> Message {
    message(
      Self.messageId, in: Self.directId, from: Self.ourDid, content: Self.content, at: Self.sentAt)
  }

  /// Writes the message while the socket is down, which holds it `sending` for the connection.
  private func holdOne() async throws {
    harness.socket.connected = false
    harness.socket.stub { $0.awaitConnected = { _ in false } }
    let held = try await repository.sendMessage(outgoingMessage())
    try #require(held.status == .sending)
  }

  private func givenStoredFailedMessage() async throws {
    try await harness.db.store(failedMessage())
  }

  private func failedMessage(
    id: String = messageId, timestamp: Int64 = sentAt, conversationId: String = directId,
    content: String = content, status: MessageStatus = .failed
  ) -> Message {
    message(
      id, in: conversationId, from: Self.ourDid, content: content, at: timestamp, status: status)
  }
}
