import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// Whistle behaviour of `MessageRepositoryImpl`: ported from nyx-android's
/// `MessageRepositoryImplWhistleTest`.
///
/// The point of the whistle design is that once the handshake is done, a whistle is a pairwise
/// chat and needs no special case in the messaging layer. These tests hold the two halves of that
/// claim: an accepted whistle sends down the ordinary 1:1 path, and a closed one refuses to send at
/// all (`docs/protocols/whistles.md`, "Handshake messages").
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplWhistleTests {
  static let conversationId = "conversation-1"
  static let messageId = "message-1"
  static let whistleDid = "did:peer:2.Ez6LSwhistle"
  static let threadDid = "did:peer:2.Ez6LSthread"
  static let newThreadDid = "did:peer:2.Ez6LSnewthread"
  static let openerDid = "did:peer:2.Ez6LSopener"
  static let otherDid = "did:peer:2.Ez6LSother"
  static let content = "More detail on what I sent."
  static let packed = "packed-didcomm-envelope"

  let harness: MessageHarness

  init() throws {
    harness = try MessageHarness()
    harness.navia.answer { _ in Self.packed }
    harness.whistleWire.carry(Self.whistleDid, up: true)
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  // MARK: - Sending in an accepted whistle

  @Test("should send a whistle message on the whistle's own link, never on the main socket")
  func sendOnTheWhistleLink() async throws {
    // Given an accepted whistle: me on the whistle DID, the organisation on its thread DID
    try await harness.db.insert(row(.active))

    // When
    let sent = try await repository.sendMessage(whistleMessage())

    // Then the participants drive sender and recipient, and the frame is the link's to pack and
    // write: the repository packs nothing and the main socket carries nothing
    #expect(sent.status == .sent)
    #expect(
      harness.whistleWire.sent.map { [$0.whistleDid, $0.to] } == [
        [Self.whistleDid, Self.threadDid]
      ])
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sent.rawValue)
  }

  @Test("should carry the message id and the basic message type in a whistle envelope")
  func carryIdAndBasicMessageType() async throws {
    // Given
    try await harness.db.insert(row(.active))

    // When
    _ = try await repository.sendMessage(whistleMessage())

    // Then a whistle after the handshake is an ordinary basic message, which is what lets the
    // existing chat handler route the organisation's replies with no changes
    let envelope = try #require(harness.whistleChatSends.first)
    #expect(envelope.id == Self.messageId)
    #expect(envelope.type == "https://example.org/protocols/basic/1.0/message")
    #expect(envelope.body == Self.content)
  }

  @Test("should keep the row sending, pack nothing and wake the link while the link is not up")
  func waitsForTheLink() async throws {
    // Given an accepted whistle whose link is waiting for Tor
    try await harness.db.insert(row(.active))
    harness.whistleWire.carry(Self.whistleDid, up: false)

    // When
    let sent = try await repository.sendMessage(whistleMessage())

    // Then the send did not wait, no frame was made, the row is queued for the link and the link
    // was asked to come up
    #expect(sent.status == .sending)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sending.rawValue)
    #expect(harness.whistleWire.sent.isEmpty)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.whistleWire.calls.contains(.wake(Self.whistleDid)))
  }

  @Test("should keep the row sending when the mediator does not answer in time")
  func keepsTheRowOnATimeout() async throws {
    try await harness.db.insert(row(.active))
    harness.whistleWire.answer = .timedOut

    let sent = try await repository.sendMessage(whistleMessage())

    #expect(sent.status == .sending)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sending.rawValue)
  }

  @Test("should fail the row when the mediator refuses it, and when the link throws")
  func failsTheRow() async throws {
    try await harness.db.insert(row(.active))
    harness.whistleWire.answer = .nacked(code: .invalid, retryAfterSeconds: nil)
    let refused = try await repository.sendMessage(whistleMessage())
    #expect(refused.status == .failed)

    try await harness.db.execute("DELETE FROM messages")
    harness.whistleWire.answer = .acked
    harness.whistleWire.failure = TestFailure("link closed")
    let thrown = try await repository.sendMessage(whistleMessage())
    #expect(thrown.status == .failed)
  }

  @Test("should queue a send while the whistle is pending")
  func queueWhilePending() async throws {
    // Given a whistle whose accept has not arrived yet: the only recipient on file is the
    // organisation's public opener DID, which never carries thread traffic (the gateway files
    // basic messages by thread DID), so a send now would be dropped on arrival.
    try await harness.db.insert(row(.pending, peerDid: Self.openerDid))
    try await harness.db.logWrites()

    // When
    let sent = try await repository.sendMessage(whistleMessage())

    // Then nothing is encrypted for the opener DID and the row stays queued as SENDING
    #expect(sent.status == .sending)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sending.rawValue)
    #expect(!(try await harness.db.writes()).contains { $0.hasPrefix("status") })
  }

  @Test("should refuse to resend while the whistle is pending")
  func refuseResendWhilePending() async throws {
    // Given a failed row of a whistle whose accept has not arrived
    try await harness.db.insert(row(.pending, peerDid: Self.openerDid))
    try await harness.db.store(whistleMessage().withStatus(.failed))
    try await harness.db.logWrites()

    // When
    let resent = try await repository.resendMessage(messageId: Self.messageId)

    // Then it is not claimed and nothing is packed to the opener DID
    #expect(resent?.status == .failed)
    #expect(harness.navia.packs.isEmpty)
    #expect(!(try await harness.db.writes()).contains { $0.hasPrefix("status") })
  }

  @Test("should flush the queue to the thread DID oldest first once the whistle is active")
  func flushOldestFirst() async throws {
    // Given an accepted whistle with the first message queued SENDING and a later one FAILED
    try await harness.db.insert(row(.active))
    try await harness.db.store(queued("first", 1, .sending))
    try await harness.db.store(queued("second", 2, .failed))

    // When
    try await repository.flushWhistleQueue(conversationId: Self.conversationId)

    // Then both go to the thread DID, in the order they were written
    #expect(harness.whistleChatSends.map(\.id) == ["first", "second"])
    #expect(
      harness.whistleChatSends.map { [$0.from, $0.to] }
        == Array(repeating: [Self.whistleDid, Self.threadDid], count: 2))
    #expect(try await harness.db.status(of: "first") == MessageStatus.sent.rawValue)
    #expect(try await harness.db.status(of: "second") == MessageStatus.sent.rawValue)
  }

  @Test("should send a row queued before a thread rebind to the new thread DID")
  func flushAfterARebind() async throws {
    // Given an accepted whistle with a message queued SENDING for the old thread DID
    try await harness.db.insert(row(.active))
    try await harness.db.store(queued("first", 1, .sending))
    // And the organisation moves the thread: the participant now names the new DID
    let moved = ConversationMapper.toDomainModel(row(.active, peerDid: Self.newThreadDid))
      .participants
    try await harness.db.conversations.updateParticipants(
      conversationId: Self.conversationId,
      participants: ConversationMapper.serializeParticipants(moved))

    // When the queue is flushed
    try await repository.flushWhistleQueue(conversationId: Self.conversationId)

    // Then the recipient is read from the participant at send time, so the row goes to the new DID
    #expect(
      harness.whistleChatSends.map { [$0.from, $0.to] } == [[Self.whistleDid, Self.newThreadDid]])
    #expect(try await harness.db.status(of: "first") == MessageStatus.sent.rawValue)
  }

  @Test("should leave the queue SENDING while the link is down, and send it in order once it is up")
  func flushWaitsForTheLink() async throws {
    // Given an accepted whistle with two rows queued and a link that is not up
    try await harness.db.insert(row(.active))
    try await harness.db.store(queued("first", 1, .sending))
    try await harness.db.store(queued("second", 2, .sending))
    harness.whistleWire.carry(Self.whistleDid, up: false)

    // When the flush runs, and again after the link authenticates
    try await repository.flushWhistleQueue(conversationId: Self.conversationId)
    #expect(harness.whistleWire.sent.isEmpty)
    #expect(try await harness.db.status(of: "first") == MessageStatus.sending.rawValue)
    harness.whistleWire.carry(Self.whistleDid, up: true)
    try await repository.flushWhistleQueue(conversationId: Self.conversationId)

    // Then the order the user wrote is kept, and each row went once
    #expect(harness.whistleChatSends.map(\.id) == ["first", "second"])
    #expect(try await harness.db.status(of: "second") == MessageStatus.sent.rawValue)
  }

  @Test("should not send a row again that the link already sent")
  func flushSendsEachRowOnce() async throws {
    try await harness.db.insert(row(.active))
    try await harness.db.store(queued("first", 1, .sending))

    try await repository.flushWhistleQueue(conversationId: Self.conversationId)
    try await repository.flushWhistleQueue(conversationId: Self.conversationId)

    #expect(harness.whistleChatSends.map(\.id) == ["first"])
  }

  @Test(
    """
    should leave a queued SENDING row of a pending whistle alone in the stale sweep and the \
    outbox list
    """)
  func leavesQueuedRowAlone() async throws {
    // Given a pending whistle with its first message queued, past the stale bound, and a FAILED
    // one that was swept earlier
    try await harness.db.insert(row(.pending, peerDid: Self.openerDid))
    try await harness.db.store(queued("first", 1, .sending))
    try await harness.db.store(queued("second", 2, .failed))

    // When
    let settled = try await repository.failStaleSendingMessages(olderThan: .max)
    let outbox = try await repository.getFailedMessages()

    // Then it stays SENDING and the outbox lists nothing for it, so no retry budget is spent
    #expect(settled == 0)
    #expect(try await harness.db.status(of: "first") == MessageStatus.sending.rawValue)
    #expect(outbox.isEmpty)
  }

  @Test("should flush nothing while the whistle is still pending or closed")
  func flushNothingUnlessActive() async throws {
    for status in [ConversationStatus.pending, .closed] {
      try await harness.db.insert(row(status))
      try await harness.db.store(queued("first", 1, .sending))

      try await repository.flushWhistleQueue(conversationId: Self.conversationId)
    }

    #expect(harness.navia.packs.isEmpty)
    #expect(harness.whistleWire.sent.isEmpty)
  }

  @Test("should flush nothing for a conversation that is not a whistle")
  func flushNothingForDirect() async throws {
    var direct = row(.active)
    direct.type = ConversationType.direct.rawValue
    try await harness.db.insert(direct)
    try await harness.db.store(queued("first", 1, .sending))

    try await repository.flushWhistleQueue(conversationId: Self.conversationId)

    #expect(harness.navia.packs.isEmpty)
    #expect(harness.whistleWire.sent.isEmpty)
  }

  @Test("should flush only the rows of the whistle it was asked about")
  func flushOnlyThatWhistle() async throws {
    // Given a second active whistle with a queued row of its own
    try await harness.db.insert(
      row(.active),
      conversationRecord(
        id: "conversation-2", type: .whistle, status: .active, name: "Other",
        participants: [
          participant("did:peer:2.Ez6LSwhistle2", "", isCurrentUser: true),
          participant("did:peer:2.Ez6LSthread2", "Other", isCurrentUser: false),
        ], orgId: "org_other"))
    try await harness.db.store(queued("first", 1, .sending))
    try await harness.db.store(
      message("other", in: "conversation-2", from: "did:peer:2.Ez6LSwhistle2", at: 1))

    try await repository.flushWhistleQueue(conversationId: Self.conversationId)

    #expect(harness.whistleChatSends.map(\.id) == ["first"])
    #expect(try await harness.db.status(of: "other") == MessageStatus.sending.rawValue)
  }

  @Test("should leave the time a message was written out of a whistle's resend of history")
  func resendOfHistoryCarriesNoOwnTime() async throws {
    // Given a whistle message the organisation has not confirmed, written an hour ago
    try await harness.db.insert(row(.active))
    try await harness.db.store(queued(Self.messageId, 1_700_000_000_000 - 3_600_000, .sent))

    // When the pair's sessions were reset
    try await repository.resendUndelivered(
      ourDid: Self.whistleDid, peerDid: Self.threadDid, haveUntil: nil)

    // Then it goes again, and the source's clock stays its own
    let resent = try #require(harness.whistleChatSends.first)
    #expect(resent.id == Self.messageId)
    #expect(resent.envelope["sent_at"] == nil)
  }

  // MARK: - Sending in a closed whistle

  @Test("should refuse to send into a closed whistle")
  func refuseIntoAClosedWhistle() async throws {
    // Given a whistle either side has closed
    try await harness.db.insert(row(.closed))

    // When
    let sent = try await repository.sendMessage(whistleMessage())

    // Then nothing is encrypted and nothing goes on the wire: the organisation's thread DID may
    // already be gone, so a send would be encrypted for a recipient that no longer routes
    #expect(sent.status == .failed)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.failed.rawValue)
  }

  @Test("should refuse to send into a closed direct conversation as well")
  func refuseIntoAClosedDirectConversation() async throws {
    // Given the same rule applied to a non-whistle row carrying the closed status
    var direct = row(.closed)
    direct.type = ConversationType.direct.rawValue
    try await harness.db.insert(direct)

    // When
    let sent = try await repository.sendMessage(whistleMessage())

    // Then
    #expect(sent.status == .failed)
    #expect(harness.sentMessages.isEmpty)
  }

  // MARK: - Routing replies back

  @Test("should find an accepted whistle by its thread DID")
  func findAnAcceptedWhistleByThreadDid() async throws {
    // Given the organisation replying from the per-thread DID the accept bound
    try await harness.db.insert(row(.active))

    // When
    let found = try await repository.findConversationByParticipantDid(Self.threadDid)

    // Then the reply lands in the whistle with no change to the chat handler
    #expect(found?.id == Self.conversationId)
    #expect(found?.type == .whistle)
  }

  @Test("should find a closed whistle by its thread DID so late traffic is still filed")
  func findAClosedWhistleByThreadDid() async throws {
    // Given a whistle the organisation closed a moment ago
    try await harness.db.insert(row(.closed))

    // When
    let found = try await repository.findConversationByParticipantDid(Self.threadDid)

    // Then a message already in flight when the close was sent still has somewhere to go
    #expect(found?.id == Self.conversationId)
  }

  @Test("should not match a DID that only appears in a display name")
  func notMatchADidInADisplayName() async throws {
    // Given a peer that named itself after another DID
    try await harness.db.insert(
      conversationRecord(
        id: Self.conversationId, type: .whistle, name: "Demo News",
        participants: [
          participant(Self.whistleDid, "", isCurrentUser: true),
          participant(Self.threadDid, Self.otherDid, isCurrentUser: false),
        ], orgId: "org_demo_news"))

    // When
    let found = try await repository.findConversationByParticipantDid(Self.otherDid)

    // Then the SQL LIKE only produced a candidate; the exact userId check rejects it
    #expect(found == nil)
  }

  // MARK: - Fixtures

  private func row(_ status: ConversationStatus, peerDid: String = threadDid) -> ConversationRecord
  {
    conversationRecord(
      id: Self.conversationId, type: .whistle, status: status, name: "Demo News",
      participants: [
        participant(Self.whistleDid, "", isCurrentUser: true),
        participant(peerDid, "Demo News", isCurrentUser: false),
      ], orgId: "org_demo_news")
  }

  /// A message of the whistle in `status`, written at `timestamp`.
  private func queued(_ id: String, _ timestamp: Int64, _ status: MessageStatus) -> Message {
    message(
      id, in: Self.conversationId, from: Self.whistleDid, content: Self.content, at: timestamp,
      status: status)
  }

  private func whistleMessage() -> Message {
    message(
      Self.messageId, in: Self.conversationId, from: Self.whistleDid, content: Self.content,
      at: 1_700_000_000_000)
  }
}
