import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// The `delivered` receipt that overtakes our own send (`docs/protocols/whistles.md`, "Messages,
/// receipts and the ratchet"), replayed against a real database: ported from nyx-android's
/// `MessageRepositoryImplReceiptRaceTest`.
///
/// A group fan-out writes `SENDING`, then packs and enqueues one copy per member, and only then
/// settles the row. A member who is online answers before that settle lands. The receipt moves the
/// row `SENDING → DELIVERED` straight away, and every settle on the send path is a compare-and-set
/// from `SENDING`, so neither the closing `SENT` nor a late `FAILED` walks it back. The faked
/// socket write is where the receipt lands, exactly where it lands in the field: after a copy has
/// left and before the loop finishes.
///
/// A receipt also settles a `FAILED` row in a direct or whistle conversation, because an attempt
/// can be marked failed after its frame left: a send cancelled between the socket write and the
/// settle, or a row the reconnect sweep recovered after a process death. The receipt takes such a
/// row out of the outbox, and a resend that loses the claim to it sends nothing. A `FAILED` group
/// row stays for the outbox, which replays it to every member.
///
/// The reconnect sweep writes the same rows from a third task, and a resend keeps the message's
/// original timestamp, so a replay of an old message looks abandoned the moment it re-enters
/// `SENDING`. The last cases pin down that the sweep leaves such a replay alone however early it
/// lands, and that a resend claims a row only from `FAILED`.
///
/// This is distinct from `MessageRepositoryImplReceiptTests`, which covers sending a receipt; this
/// file covers applying one.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplReceiptRaceTests {
  static let groupId = "group-uuid-1"
  static let directId = "direct-conversation-1"
  static let whistleId = "whistle-conversation-1"
  static let unknownTypeId = "unknown-type-conversation-1"
  static let messageId = "message-uuid-1"
  static let ourGroupDid = "did:key:zOurGroupDid000000000"
  static let bobGroupDid = "did:key:zBobGroupDid000000000"
  static let carolGroupDid = "did:key:zCarolGroupDid0000000"
  static let ourPairwiseDid = "did:key:zOurPairwise000000000"
  static let peerPairwiseDid = "did:key:zPeerPairwise00000000"
  static let ourWhistleDid = "did:key:zOurWhistleDid00000000"
  static let orgThreadDid = "did:key:zOrgThreadDid000000000"

  /// A conversation type a later build might write, which this build does not know.
  static let unknownConversationType = "BROADCAST"

  let harness: MessageHarness

  /// What each receipt that landed mid-send reported, in order.
  let receiptOutcomes = OSAllocatedUnfairLock(initialState: [Bool]())

  init() throws {
    harness = try MessageHarness()
    harness.navia.answer { pack in "packed-for-\(pack.to)" }
    harness.groups.stub {
      $0.getOurGroupDid = { groupId in groupId == Self.groupId ? Self.ourGroupDid : nil }
      $0.getOtherMemberDids = { groupId in
        groupId == Self.groupId ? [Self.bobGroupDid, Self.carolGroupDid] : []
      }
    }
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  // MARK: - The race

  @Test("a receipt that lands mid fan-out leaves the group message DELIVERED")
  func aReceiptMidFanOutLeavesDelivered() async throws {
    // Given Bob answers the moment his copy leaves, while Carol's is still to be packed
    try await givenGroupConversation()
    receiptLandsWhenSent(to: Self.bobGroupDid)

    // When
    let result = try await repository.sendMessage(outboundMessage(Self.groupId, Self.ourGroupDid))

    // Then the receipt applied to a SENDING row, and the closing SENT settle moved nothing
    #expect(receiptOutcomes.withLock { $0 } == [true])
    #expect(result.status == .delivered)
    #expect(try await storedStatus() == MessageStatus.delivered.rawValue)
  }

  @Test("a receipt that lands before a 1-to-1 send settles leaves it DELIVERED")
  func aReceiptBeforeADirectSettleLeavesDelivered() async throws {
    // Given the peer answers inside the window between the socket write and the status write
    try await givenDirectConversation()
    receiptLandsWhenSent(to: Self.peerPairwiseDid)

    // When
    let result = try await repository.sendMessage(
      outboundMessage(Self.directId, Self.ourPairwiseDid))

    // Then
    #expect(receiptOutcomes.withLock { $0 } == [true])
    #expect(result.status == .delivered)
    #expect(try await storedStatus() == MessageStatus.delivered.rawValue)
  }

  @Test("a receipt keeps the message DELIVERED when the rest of the fan-out fails")
  func aReceiptKeepsDeliveredWhenTheRestFails() async throws {
    // Given Bob's copy reached him (his receipt proves it) even though the socket reported an
    // error, and Carol's copy fails outright, so this attempt counts zero deliveries
    try await givenGroupConversation()
    receiptLandsWhenSent(
      to: Self.bobGroupDid, thenThrow: TestFailure("socket closed"),
      otherwise: TestFailure("socket closed"))

    // When
    let result = try await repository.sendMessage(outboundMessage(Self.groupId, Self.ourGroupDid))

    // Then the FAILED settle moved nothing: a member holds the message, so it is not handed to the
    // outbox to be sent to everyone again (docs/protocols/groups.md)
    #expect(result.status == .delivered)
    #expect(try await storedStatus() == MessageStatus.delivered.rawValue)
  }

  @Test("a receipt keeps the message DELIVERED when the send is cancelled")
  func aReceiptKeepsDeliveredWhenTheSendIsCancelled() async throws {
    // Given the chat closes (or a reconnect cancels the outbox sweep) right after Bob answered
    try await givenGroupConversation()
    receiptLandsWhenSent(to: Self.bobGroupDid, thenThrow: CancellationError())

    // When
    await #expect(throws: CancellationError.self) {
      try await repository.sendMessage(outboundMessage(Self.groupId, Self.ourGroupDid))
    }

    // Then the FAILED settle on the way out, where the cancellation does not reach, moved nothing
    #expect(try await storedStatus() == MessageStatus.delivered.rawValue)
  }

  // MARK: - The ordinary cases, on the same SQL

  @Test("a send with no receipt in flight settles SENT and a later receipt moves it")
  func aSendSettlesSentAndALaterReceiptMovesIt() async throws {
    // Given
    try await givenGroupConversation()

    // When
    let result = try await repository.sendMessage(outboundMessage(Self.groupId, Self.ourGroupDid))
    let firstReceipt = try await repository.markDelivered(messageId: Self.messageId)
    let secondReceipt = try await repository.markDelivered(messageId: Self.messageId)

    // Then the first member to confirm wins and the second moves nothing
    #expect(result.status == .sent)
    #expect(firstReceipt)
    #expect(!secondReceipt)
    #expect(try await storedStatus() == MessageStatus.delivered.rawValue)
  }

  // MARK: - Receipts for FAILED rows

  @Test("a receipt for a FAILED 1-to-1 message moves it to DELIVERED and out of the outbox")
  func aReceiptForAFailedDirectMessage() async throws {
    // Given an attempt the socket reported as failed, although the frame reached the peer
    try await givenDirectConversation()
    harness.socket.stub { $0.sendRouted = { _ in throw TestFailure("socket closed") } }
    let result = try await repository.sendMessage(
      outboundMessage(Self.directId, Self.ourPairwiseDid))

    // When the peer's receipt arrives
    let moved = try await repository.markDelivered(messageId: Self.messageId)

    // Then the one recipient holds it, so the outbox has nothing left to replay
    #expect(result.status == .failed)
    #expect(moved)
    #expect(try await storedStatus() == MessageStatus.delivered.rawValue)
    #expect(try await repository.getFailedMessages().isEmpty)
  }

  @Test("a receipt for a FAILED whistle message moves it to DELIVERED and out of the outbox")
  func aReceiptForAFailedWhistleMessage() async throws {
    // Given an accepted whistle whose attempt the socket reported as failed, although the frame
    // reached the organisation's thread DID
    try await givenWhistleConversation()
    harness.whistleWire.carry(Self.ourWhistleDid, up: true)
    harness.whistleWire.failure = TestFailure("link closed")
    let result = try await repository.sendMessage(
      outboundMessage(Self.whistleId, Self.ourWhistleDid))

    // When the organisation's receipt arrives
    let moved = try await repository.markDelivered(messageId: Self.messageId)

    // Then a whistle thread has one recipient, so the outbox has nothing left to replay
    #expect(result.status == .failed)
    #expect(moved)
    #expect(try await storedStatus() == MessageStatus.delivered.rawValue)
    #expect(try await repository.getFailedMessages().isEmpty)
  }

  @Test("a receipt for a FAILED message in a conversation of unknown type leaves it FAILED")
  func aReceiptInAConversationOfUnknownType() async throws {
    // Given a FAILED row in a conversation whose type this build cannot read. A conversation
    // cannot be gone while its messages remain (the foreign key cascades), so an unknown type is
    // the case where the fallback decides
    try await givenConversationOfUnknownType()
    try await storeMessage(Self.unknownTypeId, Self.ourPairwiseDid, .failed)

    // When a receipt arrives for it
    let moved = try await repository.markDelivered(messageId: Self.messageId)

    // Then the fallback is the group set: FAILED moves only where the conversation is known to
    // have a single recipient, so the row stays for the outbox
    #expect(!moved)
    #expect(try await storedStatus() == MessageStatus.failed.rawValue)
    #expect(try await repository.getFailedMessages().map(\.id) == [Self.messageId])
  }

  @Test("a receipt for a FAILED group message leaves it for the outbox")
  func aReceiptForAFailedGroupMessage() async throws {
    // Given an attempt that reached nobody, as far as the send path could tell
    try await givenGroupConversation()
    harness.socket.stub { $0.sendRouted = { _ in throw TestFailure("socket closed") } }
    let result = try await repository.sendMessage(outboundMessage(Self.groupId, Self.ourGroupDid))

    // When one member's receipt arrives for it anyway
    let moved = try await repository.markDelivered(messageId: Self.messageId)

    // Then the row stays FAILED: the outbox replays it under the same id to every member, and one
    // member's receipt says nothing about the others (docs/protocols/groups.md)
    #expect(result.status == .failed)
    #expect(!moved)
    #expect(try await storedStatus() == MessageStatus.failed.rawValue)
    #expect(try await repository.getFailedMessages().map(\.id) == [Self.messageId])
  }

  @Test("a receipt after a cancelled 1-to-1 send moves the message to DELIVERED")
  func aReceiptAfterACancelledDirectSend() async throws {
    // Given the chat closes between the socket write and the settle, so the frame left and the
    // settle on the way out, where the cancellation does not reach, marks the row FAILED
    try await givenDirectConversation()
    harness.socket.stub {
      $0.sendRouted = { routed in
        let frame = routed.frame
        if frame == "packed-for-\(Self.peerPairwiseDid)" { throw CancellationError() }
      }
    }
    await #expect(throws: CancellationError.self) {
      try await repository.sendMessage(outboundMessage(Self.directId, Self.ourPairwiseDid))
    }
    #expect(try await storedStatus() == MessageStatus.failed.rawValue)

    // When the peer's receipt arrives
    let moved = try await repository.markDelivered(messageId: Self.messageId)

    // Then
    #expect(moved)
    #expect(try await storedStatus() == MessageStatus.delivered.rawValue)
    #expect(try await repository.getFailedMessages().isEmpty)
  }

  @Test("a receipt for a 1-to-1 message recovered after a process death moves it to DELIVERED")
  func aReceiptForARecoveredDirectMessage() async throws {
    // Given a row a dead process left in SENDING, which the reconnect sweep settles FAILED
    try await givenDirectConversation()
    try await storeMessage(Self.directId, Self.ourPairwiseDid, .sending)
    #expect(try await repository.failStaleSendingMessages(olderThan: currentTimeMillis()) == 1)

    // When the peer's receipt for the frame that did leave arrives
    let moved = try await repository.markDelivered(messageId: Self.messageId)

    // Then
    #expect(moved)
    #expect(try await storedStatus() == MessageStatus.delivered.rawValue)
  }

  @Test("a resend that loses its claim to a receipt sends nothing")
  func aResendThatLosesItsClaimSendsNothing() async throws {
    // Given a FAILED 1:1 message the peer has confirmed just before the outbox reaches it
    try await givenDirectConversation()
    try await storeMessage(Self.directId, Self.ourPairwiseDid, .failed)
    #expect(try await repository.markDelivered(messageId: Self.messageId))

    // When
    let result = try await repository.resendMessage(messageId: Self.messageId)

    // Then the claim from FAILED moved nothing, so the message stayed off the wire
    #expect(result?.status == .delivered)
    #expect(try await storedStatus() == MessageStatus.delivered.rawValue)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("a receipt that lands during a resend leaves the message DELIVERED")
  func aReceiptDuringAResendLeavesDelivered() async throws {
    // Given a FAILED 1:1 message whose resend wins the claim, and the peer's receipt landing
    // between the socket write and the settle
    try await givenDirectConversation()
    try await storeMessage(Self.directId, Self.ourPairwiseDid, .failed)
    receiptLandsWhenSent(to: Self.peerPairwiseDid)

    // When
    let result = try await repository.resendMessage(messageId: Self.messageId)

    // Then the receipt moved the SENDING row, and the closing SENT settle moved nothing
    #expect(receiptOutcomes.withLock { $0 } == [true])
    #expect(result?.status == .delivered)
    #expect(try await storedStatus() == MessageStatus.delivered.rawValue)
  }

  // MARK: - The reconnect sweep and the resend claim

  @Test("a stale sweep during a resend of an old message leaves it SENT")
  func aStaleSweepDuringAResendLeavesItSent() async throws {
    // Given a message that failed long ago: its timestamp alone makes its SENDING row look
    // abandoned, and a reconnect sweep runs both the instant the row re-enters SENDING and while
    // its copy is on the socket
    try await givenDirectConversation()
    try await storeMessage(Self.directId, Self.ourPairwiseDid, .failed)
    let sweeps = OSAllocatedUnfairLock(initialState: [Int]())
    let repository = repository
    let db = harness.db
    let sweep: @Sendable () async throws -> Void = {
      let settled = try await repository.failStaleSendingMessages(olderThan: currentTimeMillis())
      sweeps.withLock { $0.append(settled) }
    }
    sweepingWhenSending(sweep, db: db)
    harness.socket.stub {
      $0.sendRouted = { routed in
        let frame = routed.frame
        if frame == "packed-for-\(Self.peerPairwiseDid)" { try await sweep() }
      }
    }

    // When
    let result = try await repository.resendMessage(messageId: Self.messageId)

    // Then neither sweep settled the replay, so the send settles it SENT and the outbox never
    // sees a message that went out
    #expect(sweeps.withLock { $0 } == [0, 0])
    #expect(result?.status == .sent)
    #expect(try await storedStatus() == MessageStatus.sent.rawValue)
  }

  @Test("a resend of a DELIVERED message leaves it DELIVERED and sends nothing")
  func aResendOfADeliveredMessageSendsNothing() async throws {
    // Given a message its recipient already confirmed
    try await givenDirectConversation()
    try await storeMessage(Self.directId, Self.ourPairwiseDid, .delivered)

    // When
    let result = try await repository.resendMessage(messageId: Self.messageId)

    // Then the claim from FAILED moved nothing, so the message stayed off the wire
    #expect(result?.status == .delivered)
    #expect(try await storedStatus() == MessageStatus.delivered.rawValue)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  // MARK: - Deletes beside a receipt

  @Test("a receipt that lands while a message is deleted leaves it DELIVERED")
  func receiptDuringADelete() async throws {
    // Given a SENT 1-to-1 message whose receipt lands after the delete has read the row and before
    // it writes: the attachment check runs between the two
    try await givenDirectConversation()
    try await harness.db.store(sentMessage(.sent))
    let repository = repository
    let receiptOutcomes = receiptOutcomes
    harness.attachments.stub {
      $0.hasItems = { messageId in
        let moved = try await repository.markDelivered(messageId: messageId)
        receiptOutcomes.withLock { $0.append(moved) }
        return false
      }
    }

    // When
    try await repository.deleteMessage(messageId: Self.messageId)

    // Then the content is cleared and the receipt's status stays
    #expect(receiptOutcomes.withLock { $0 } == [true])
    let stored = try #require(try await harness.db.messages.getMessageById(Self.messageId))
    #expect(stored.content.isEmpty)
    #expect(stored.status == MessageStatus.delivered.rawValue)
  }

  // MARK: - Helpers

  /// Runs `onSending` at the first step after a resend's claim puts the row into `SENDING`: the
  /// window between that write and the socket work, where a reconnect sweep can land. The
  /// attachment check right after the claim is that step, and it finds the row in `SENDING` only
  /// there.
  private func sweepingWhenSending(
    _ onSending: @escaping @Sendable () async throws -> Void, db: TestDatabase
  ) {
    harness.attachments.stub {
      $0.hasItems = { messageId in
        if try await db.status(of: messageId) == MessageStatus.sending.rawValue {
          try await onSending()
        }
        return false
      }
    }
  }

  private func storeMessage(
    _ conversationId: String, _ senderId: String, _ status: MessageStatus
  ) async throws {
    try await harness.db.store(
      message(Self.messageId, in: conversationId, from: senderId, status: status))
  }

  /// Applies a receipt for the message from inside the socket write addressed to `to`, the way the
  /// ordered inbound pipeline would while this send is still running, then throws `thenThrow`; a
  /// write addressed to anyone else throws `otherwise`.
  private func receiptLandsWhenSent(
    to recipientDid: String, thenThrow: (any Error & Sendable)? = nil,
    otherwise: (any Error & Sendable)? = nil
  ) {
    let repository = repository
    let receiptOutcomes = receiptOutcomes
    harness.socket.stub {
      $0.sendRouted = { routed in
        let frame = routed.frame
        guard frame == "packed-for-\(recipientDid)" else {
          if let otherwise { throw otherwise }
          return
        }
        let moved = try await repository.markDelivered(messageId: Self.messageId)
        receiptOutcomes.withLock { $0.append(moved) }
        if let thenThrow { throw thenThrow }
      }
    }
  }

  private func storedStatus() async throws -> String? {
    try await harness.db.status(of: Self.messageId)
  }

  private func givenGroupConversation() async throws {
    try await harness.db.insert(
      conversationRecord(
        id: Self.groupId, type: .group,
        name: "Chat",
        participants: [
          participant(Self.ourGroupDid, "Alice", isCurrentUser: true),
          participant(Self.bobGroupDid, "Peer", isCurrentUser: false),
          participant(Self.carolGroupDid, "Peer", isCurrentUser: false),
        ]))
  }

  private func givenDirectConversation() async throws {
    try await harness.db.insert(
      conversationRecord(
        id: Self.directId,
        name: "Chat",
        participants: [
          participant(Self.ourPairwiseDid, "Alice", isCurrentUser: true),
          participant(Self.peerPairwiseDid, "Peer", isCurrentUser: false),
        ]))
  }

  private func givenWhistleConversation() async throws {
    try await harness.db.insert(
      conversationRecord(
        id: Self.whistleId, type: .whistle,
        name: "Chat",
        participants: [
          participant(Self.ourWhistleDid, "Alice", isCurrentUser: true),
          participant(Self.orgThreadDid, "Peer", isCurrentUser: false),
        ]))
  }

  private func givenConversationOfUnknownType() async throws {
    var row = conversationRecord(
      id: Self.unknownTypeId,
      name: "Chat",
      participants: [
        participant(Self.ourPairwiseDid, "Alice", isCurrentUser: true),
        participant(Self.peerPairwiseDid, "Peer", isCurrentUser: false),
      ])
    row.type = Self.unknownConversationType
    try await harness.db.insert(row)
  }

  private func outboundMessage(_ conversationId: String, _ senderId: String) -> Message {
    message(Self.messageId, in: conversationId, from: senderId)
  }

  /// Our 1-to-1 message in `status`.
  private func sentMessage(_ status: MessageStatus) -> Message {
    message(
      Self.messageId, in: Self.directId, from: Self.ourPairwiseDid,
      at: harness.wallClock.currentTimeMillis, status: status)
  }
}
