import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// Per-recipient delivery of a group message (`docs/protocols/groups.md`, "Reliability"), against a
/// real database: ported from nyx-android's `MessageRepositoryImplRecipientDeliveryTest`.
///
/// Each recipient's copy has a row in `message_recipients`: `SENDING` before the copy leaves, then
/// `SENT` or `FAILED` by the send result and `DELIVERED` by that recipient's receipt, every move a
/// compare-and-set. The message's own status is still `SENT` once one recipient is reached and
/// `FAILED` when none is. The outbox replays a message that reached somebody to its `FAILED`
/// recipients who are still members only, under the same id, and the message never moves back.
/// Navia and the socket are fakes, the socket refusing the copies addressed to `refused`.
///
/// Room can resume a committed write with an exception, which is how the Android test cuts an
/// attempt short right after its claim. A GRDB write throws or commits, so here the failure lands
/// on the next step after the claim: the first pack, for a cancellation, or the first recipient
/// row's move to `SENT`, for an error.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplRecipientDeliveryTests {
  static let groupId = "group-uuid-1"
  static let messageId = "message-uuid-1"
  static let ourGroupDid = "did:key:zOurGroupDid000000000"
  static let bobGroupDid = "did:key:zBobGroupDid000000000"
  static let carolGroupDid = "did:key:zCarolGroupDid0000000"
  static let davidGroupDid = "did:key:zDavidGroupDid0000000"

  /// When we and the first members joined: before every message here.
  static let joinedAt: Int64 = 500
  static let sentAt: Int64 = 1_000

  let harness: MessageHarness

  /// Recipients whose copy the socket refuses.
  let refused = OSAllocatedUnfairLock(initialState: Set<String>())

  /// Recipients whose copy the mediator answers `gone`: their account is closed.
  let gone = OSAllocatedUnfairLock(initialState: Set<String>())

  /// Every copy the socket took, as "message id>recipient".
  let wire = OSAllocatedUnfairLock(initialState: [String]())

  /// Runs inside the socket write of the copy addressed to the key, before it returns.
  let onWrite = OSAllocatedUnfairLock(
    initialState: [String: @Sendable () async throws -> Void]())

  init() async throws {
    harness = try MessageHarness()
    let db = harness.db
    let refused = refused
    let gone = gone
    let wire = wire
    let onWrite = onWrite
    // A copy packs to "<its message id>><its recipient>", so the wire shows the id each one carries
    harness.navia.answer { pack in "\(pack.id)>\(pack.to)" }
    harness.socket.stub {
      $0.sendRouted = { routed in
        let frame = routed.frame
        let recipientDid = String(frame.drop { $0 != ">" }.dropFirst())
        if let hook = onWrite.withLock({ $0[recipientDid] }) { try await hook() }
        if refused.withLock({ $0.contains(recipientDid) }) { throw TestFailure("socket closed") }
        if gone.withLock({ $0.contains(recipientDid) }) {
          throw MediatorNackedError(code: .gone, retryAfterSeconds: nil)
        }
        wire.withLock { $0.append(frame) }
      }
    }
    // The member table is the one source of who is in the group, for the send and the outbox alike
    harness.groups.stub {
      $0.getOurGroupDid = { groupId in groupId == Self.groupId ? Self.ourGroupDid : nil }
      $0.getOtherMemberDids = { groupId in
        try await db.groupMembers.getOtherMemberDids(groupId: groupId)
      }
      $0.getMembersJoinedAfter = { groupId, writtenAt in
        try await db.groupMembers.getOtherMemberDidsJoinedAfter(
          groupId: groupId, writtenAt: writtenAt)
      }
      $0.hasPendingInvites = { groupId, writtenAt in
        try await db.groupInvites.hasPendingInviteBy(groupId: groupId, writtenAt: writtenAt)
      }
    }

    try await givenGroup(Self.bobGroupDid, Self.carolGroupDid)
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  // MARK: - The first send

  @Test("should write a row per recipient and move each to SENT when every copy leaves")
  func aRowPerRecipientEachSent() async throws {
    // When
    let result = try await repository.sendMessage(outboundMessage())

    // Then
    #expect(result.status == .sent)
    #expect(
      try await recipientStatuses() == [
        Self.bobGroupDid: MessageRecipientStatus.sent.rawValue,
        Self.carolGroupDid: MessageRecipientStatus.sent.rawValue,
      ])
    #expect(try await repository.getFailedMessages().isEmpty)
  }

  @Test("should write the rows in SENDING before the first copy leaves")
  func rowsInSendingBeforeTheFirstCopy() async throws {
    // Given a look at the rows from inside Bob's socket write, the first copy of the fan-out
    let seenAtFirstWrite = OSAllocatedUnfairLock(initialState: [String: String]())
    let db = harness.db
    onWrite.withLock {
      $0[Self.bobGroupDid] = {
        let seen = try await db.recipientStatuses(Self.messageId)
        seenAtFirstWrite.withLock { $0 = seen }
      }
    }

    // When
    _ = try await repository.sendMessage(outboundMessage())

    // Then every recipient already had its row, still in SENDING
    #expect(
      seenAtFirstWrite.withLock { $0 } == [
        Self.bobGroupDid: MessageRecipientStatus.sending.rawValue,
        Self.carolGroupDid: MessageRecipientStatus.sending.rawValue,
      ])
  }

  @Test("should keep the message SENT and list it in the outbox when one recipient failed")
  func sentAndOwedWhenOneRecipientFailed() async throws {
    // Given
    refuse(Self.carolGroupDid)

    // When
    let result = try await repository.sendMessage(outboundMessage())

    // Then the message reached Bob, and Carol is owed a copy
    #expect(result.status == .sent)
    #expect(
      try await recipientStatuses() == [
        Self.bobGroupDid: MessageRecipientStatus.sent.rawValue,
        Self.carolGroupDid: MessageRecipientStatus.failed.rawValue,
      ])
    #expect(try await repository.getFailedMessages().map(\.id) == [Self.messageId])
  }

  @Test(
    "should deliver to the other members and settle SENT when one member's copy is answered gone")
  func goneMemberDoesNotStopTheOthers() async throws {
    // Given Carol closed her account
    gone.withLock { $0.insert(Self.carolGroupDid) }

    // When
    let result = try await repository.sendMessage(outboundMessage())

    // Then Bob has it, Carol's row is final, and nothing is owed
    #expect(result.status == .sent)
    #expect(wire.withLock { $0 } == ["\(Self.messageId)>\(Self.bobGroupDid)"])
    #expect(
      try await recipientStatuses() == [
        Self.bobGroupDid: MessageRecipientStatus.sent.rawValue,
        Self.carolGroupDid: MessageRecipientStatus.gone.rawValue,
      ])
    #expect(try await repository.getFailedMessages().isEmpty)
    #expect(try await repository.resendToFailedRecipients(messageId: Self.messageId) == nil)
  }

  @Test(
    "should hold the first message of a group whose invitees have not joined, and send it when one does"
  )
  func heldUntilTheFirstMemberJoins() async throws {
    // Given - a new group: our own row only, an invite still unanswered
    try await givenNoMembers()
    try await givenInvite(Self.carolGroupDid, createdAt: Self.sentAt - 100)

    // When
    let held = try await repository.sendMessage(outboundMessage())

    // Then - nothing left, and the sweep does not fail it
    #expect(held.status == .sending)
    #expect(wire.withLock { $0.isEmpty })
    #expect(try await repository.failStaleSendingMessages(olderThan: .max) == 0)

    // When - the invitee joins
    try await givenAccepted(Self.carolGroupDid, at: Self.sentAt + 1_000)
    await repository.flushGroupQueue(groupId: Self.groupId)

    // Then
    #expect(wire.withLock { $0 } == ["\(Self.messageId)>\(Self.carolGroupDid)"])
    #expect(
      try await harness.db.messages.getMessageById(Self.messageId)?.status
        == MessageStatus.sent.rawValue)
  }

  @Test("should keep a held message from a member invited after it was written")
  func heldFromALaterInvitee() async throws {
    // Given - Carol's invite was out when the message was written, David's came after it
    try await givenNoMembers()
    try await givenInvite(Self.carolGroupDid, createdAt: Self.sentAt - 100)
    try await givenInvite(Self.davidGroupDid, createdAt: Self.sentAt + 500)
    _ = try await repository.sendMessage(outboundMessage())

    // When - David joins first
    try await givenAccepted(Self.davidGroupDid, at: Self.sentAt + 1_000)
    await repository.flushGroupQueue(groupId: Self.groupId)

    // Then - it is not his, and it still waits for Carol
    #expect(wire.withLock { $0.isEmpty })
    #expect(try await repository.failStaleSendingMessages(olderThan: .max) == 0)

    // When - Carol joins
    try await givenAccepted(Self.carolGroupDid, at: Self.sentAt + 2_000)
    await repository.flushGroupQueue(groupId: Self.groupId)

    // Then - it goes to her alone
    #expect(wire.withLock { $0 } == ["\(Self.messageId)>\(Self.carolGroupDid)"])
  }

  @Test("should fail a held message whose invitee declined, and never replay it to a later member")
  func heldFailsWhenItsInviteeDeclines() async throws {
    // Given - the message waits for Carol, who declines, and David, invited later, joins
    try await givenNoMembers()
    try await givenInvite(Self.carolGroupDid, createdAt: Self.sentAt - 100)
    _ = try await repository.sendMessage(outboundMessage())
    try await harness.db.groupInvites.updateInviteStatusByNonce(
      nonce: nonce(of: Self.carolGroupDid), status: GroupInviteStatus.rejected.rawValue)
    try await givenInvite(Self.davidGroupDid, createdAt: Self.sentAt + 500)
    try await givenAccepted(Self.davidGroupDid, at: Self.sentAt + 1_000)

    // When - the flush, then the outbox's replay
    await repository.flushGroupQueue(groupId: Self.groupId)
    let replayed = try await repository.resendMessage(messageId: Self.messageId)

    // Then - nobody it was written for is left: it fails, and David gets nothing
    #expect(replayed?.status == .failed)
    #expect(wire.withLock { $0.isEmpty })
  }

  @Test("should replay a message that reached nobody to the members it was written for only")
  func replayGoesToTheMembersOfItsTime() async throws {
    // Given - a message that failed before any copy left, and David added since, with no invite
    // of ours
    try await harness.db.messages.insertMessage(
      MessageRecord(
        id: Self.messageId, wireId: Self.messageId, conversationId: Self.groupId,
        senderId: Self.ourGroupDid, content: "zdravo svima", timestamp: Self.sentAt,
        status: MessageStatus.failed.rawValue, type: "TEXT"))
    _ = try await harness.db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.groupId, groupDid: Self.davidGroupDid, displayName: "David",
        addedAt: Self.sentAt + 1_000, addedByDid: Self.bobGroupDid))

    // When
    let replayed = try await repository.resendMessage(messageId: Self.messageId)

    // Then
    #expect(replayed?.status == .sent)
    #expect(
      wire.withLock { $0 }.sorted() == [
        "\(Self.messageId)>\(Self.bobGroupDid)", "\(Self.messageId)>\(Self.carolGroupDid)",
      ])
  }

  @Test("should mark the message FAILED when the group has no member and no invite is waiting")
  func failedWhenNobodyIsComing() async throws {
    try await givenNoMembers()

    let result = try await repository.sendMessage(outboundMessage())

    #expect(result.status == .failed)
  }

  @Test(
    "should settle the message SENT, with no copy owed, when every member's copy is answered gone")
  func sentWhenEveryMemberIsGone() async throws {
    // Given
    gone.withLock { $0.formUnion([Self.bobGroupDid, Self.carolGroupDid]) }

    // When
    let result = try await repository.sendMessage(outboundMessage())

    // Then
    #expect(result.status == .sent)
    #expect(
      try await recipientStatuses() == [
        Self.bobGroupDid: MessageRecipientStatus.gone.rawValue,
        Self.carolGroupDid: MessageRecipientStatus.gone.rawValue,
      ])
  }

  @Test("should mark the message FAILED when every recipient failed")
  func failedWhenEveryRecipientFailed() async throws {
    // Given
    refuse(Self.bobGroupDid, Self.carolGroupDid)

    // When
    let result = try await repository.sendMessage(outboundMessage())

    // Then
    #expect(result.status == .failed)
    #expect(
      try await recipientStatuses() == [
        Self.bobGroupDid: MessageRecipientStatus.failed.rawValue,
        Self.carolGroupDid: MessageRecipientStatus.failed.rawValue,
      ])
  }

  @Test("should mark a recipient FAILED when their copy fails to pack")
  func recipientFailedWhenTheirCopyFailsToPack() async throws {
    // Given
    harness.navia.answer { pack in
      if pack.to == Self.carolGroupDid { throw TestFailure("pack failed") }
      return "\(pack.id)>\(pack.to)"
    }

    // When
    let result = try await repository.sendMessage(outboundMessage())

    // Then
    #expect(result.status == .sent)
    #expect(
      try await recipientStatuses()[Self.carolGroupDid] == MessageRecipientStatus.failed.rawValue)
  }

  // MARK: - The receipt and the send result

  @Test("should keep a recipient DELIVERED when their receipt lands before the send result")
  func deliveredWhenTheReceiptLandsFirst() async throws {
    // Given Bob's receipt is applied inside his own socket write, before the send path settles
    // his row
    let receipts = OSAllocatedUnfairLock(initialState: [Bool]())
    let repository = repository
    onWrite.withLock {
      $0[Self.bobGroupDid] = {
        let byRecipient = try await repository.markRecipientDelivered(
          messageId: Self.messageId, recipientDid: Self.bobGroupDid)
        let byMessage = try await repository.markDelivered(messageId: Self.messageId)
        receipts.withLock { $0 += [byRecipient, byMessage] }
      }
    }

    // When
    let result = try await repository.sendMessage(outboundMessage())

    // Then the SENT settle of Bob's row found it past SENDING and left it, and the message is
    // DELIVERED, the first member to confirm
    #expect(receipts.withLock { $0 } == [true, true])
    #expect(
      try await recipientStatuses()[Self.bobGroupDid] == MessageRecipientStatus.delivered.rawValue)
    #expect(
      try await recipientStatuses()[Self.carolGroupDid] == MessageRecipientStatus.sent.rawValue)
    #expect(result.status == .delivered)
  }

  @Test("should keep a recipient DELIVERED when their copy is reported failed after the receipt")
  func deliveredWhenTheCopyFailsAfterTheReceipt() async throws {
    // Given Bob's receipt lands and then the socket reports his write as failed
    let repository = repository
    onWrite.withLock {
      $0[Self.bobGroupDid] = {
        _ = try await repository.markRecipientDelivered(
          messageId: Self.messageId, recipientDid: Self.bobGroupDid)
      }
    }
    refuse(Self.bobGroupDid)

    // When
    _ = try await repository.sendMessage(outboundMessage())

    // Then the attempt's closing FAILED for rows still SENDING did not touch his
    #expect(
      try await recipientStatuses()[Self.bobGroupDid] == MessageRecipientStatus.delivered.rawValue)
  }

  @Test("should move a FAILED recipient to DELIVERED on their receipt and stop owing them")
  func failedRecipientDeliveredOnTheirReceipt() async throws {
    // Given Carol's write was reported failed although her copy arrived
    refuse(Self.carolGroupDid)
    _ = try await repository.sendMessage(outboundMessage())

    // When her receipt arrives
    let moved = try await repository.markRecipientDelivered(
      messageId: Self.messageId, recipientDid: Self.carolGroupDid)

    // Then her row is DELIVERED, the message keeps its status, and the outbox owes nobody
    #expect(moved)
    #expect(
      try await recipientStatuses()[Self.carolGroupDid] == MessageRecipientStatus.delivered.rawValue
    )
    #expect(try await storedStatus() == MessageStatus.sent.rawValue)
    #expect(try await repository.getFailedMessages().isEmpty)
  }

  @Test("should refuse a recipient move from a status other than the one expected")
  func refuseAMoveFromAnotherStatus() async throws {
    // Given Bob's row is DELIVERED
    _ = try await repository.sendMessage(outboundMessage())
    _ = try await repository.markRecipientDelivered(
      messageId: Self.messageId, recipientDid: Self.bobGroupDid)

    // When a send result and a second receipt try to move it
    let bySendResult = try await harness.db.messages.transitionRecipientStatus(
      messageId: Self.messageId, recipientDid: Self.bobGroupDid,
      from: [MessageRecipientStatus.sending.rawValue], to: MessageRecipientStatus.failed.rawValue,
      now: 5_000)
    let bySecondReceipt = try await repository.markRecipientDelivered(
      messageId: Self.messageId, recipientDid: Self.bobGroupDid)

    // Then neither moved it
    #expect(bySendResult == 0)
    #expect(!bySecondReceipt)
    #expect(
      try await recipientStatuses()[Self.bobGroupDid] == MessageRecipientStatus.delivered.rawValue)
  }

  // MARK: - The replay to failed recipients

  @Test("should replay a SENT message only to its FAILED recipients under the same id")
  func replayOnlyToFailedRecipients() async throws {
    // Given Carol was missed
    refuse(Self.carolGroupDid)
    _ = try await repository.sendMessage(outboundMessage())
    resetSocket()

    // When
    let everyoneReached = try await repository.resendToFailedRecipients(messageId: Self.messageId)

    // Then only Carol got a copy, carrying the message's own id, and the message stays SENT
    #expect(everyoneReached == true)
    #expect(wire.withLock { $0 } == ["\(Self.messageId)>\(Self.carolGroupDid)"])
    #expect(
      try await recipientStatuses()[Self.carolGroupDid] == MessageRecipientStatus.sent.rawValue)
    #expect(try await storedStatus() == MessageStatus.sent.rawValue)
    #expect(try await repository.getFailedMessages().isEmpty)
  }

  @Test("should keep a DELIVERED message DELIVERED through a replay")
  func deliveredThroughAReplay() async throws {
    // Given Bob confirmed the message and Carol was missed
    refuse(Self.carolGroupDid)
    _ = try await repository.sendMessage(outboundMessage())
    _ = try await repository.markRecipientDelivered(
      messageId: Self.messageId, recipientDid: Self.bobGroupDid)
    _ = try await repository.markDelivered(messageId: Self.messageId)
    refused.withLock { $0.removeAll() }

    // When
    let everyoneReached = try await repository.resendToFailedRecipients(messageId: Self.messageId)

    // Then
    #expect(everyoneReached == true)
    #expect(try await storedStatus() == MessageStatus.delivered.rawValue)
  }

  @Test("should leave a replay that fails again owed and the message SENT")
  func aReplayThatFailsAgainStaysOwed() async throws {
    // Given Carol was missed, and is missed again
    refuse(Self.carolGroupDid)
    _ = try await repository.sendMessage(outboundMessage())

    // When
    let everyoneReached = try await repository.resendToFailedRecipients(messageId: Self.messageId)

    // Then
    #expect(everyoneReached == false)
    #expect(
      try await recipientStatuses()[Self.carolGroupDid] == MessageRecipientStatus.failed.rawValue)
    #expect(try await storedStatus() == MessageStatus.sent.rawValue)
    #expect(try await repository.getFailedMessages().map(\.id) == [Self.messageId])
  }

  @Test("should skip a failed recipient who left the group and keep their row FAILED")
  func skipARecipientWhoLeft() async throws {
    // Given Carol was missed, then left the group
    refuse(Self.carolGroupDid)
    _ = try await repository.sendMessage(outboundMessage())
    resetSocket()
    try await markLeft(Self.carolGroupDid)

    // When
    let listed = try await repository.getFailedMessages()
    let everyoneReached = try await repository.resendToFailedRecipients(messageId: Self.messageId)

    // Then nobody is owed a copy, nothing is sent, and her row stays as it was
    #expect(listed.isEmpty)
    #expect(everyoneReached == nil)
    #expect(wire.withLock { $0 }.isEmpty)
    #expect(
      try await recipientStatuses()[Self.carolGroupDid] == MessageRecipientStatus.failed.rawValue)
  }

  @Test("should replay only to the failed recipients who are still members")
  func replayOnlyToFailedRecipientsStillMembers() async throws {
    // Given Carol and David were missed, then David left
    try await givenMember(Self.davidGroupDid)
    refuse(Self.carolGroupDid, Self.davidGroupDid)
    _ = try await repository.sendMessage(outboundMessage())
    resetSocket()
    try await markLeft(Self.davidGroupDid)

    // When
    let everyoneReached = try await repository.resendToFailedRecipients(messageId: Self.messageId)

    // Then
    #expect(everyoneReached == true)
    #expect(wire.withLock { $0 } == ["\(Self.messageId)>\(Self.carolGroupDid)"])
    #expect(
      try await recipientStatuses()[Self.davidGroupDid] == MessageRecipientStatus.failed.rawValue)
  }

  @Test("should not replay a recipient whose receipt took their row first")
  func noReplayForARecipientWhoseReceiptCameFirst() async throws {
    // Given Carol's write was reported failed, and her receipt arrived after all
    refuse(Self.carolGroupDid)
    _ = try await repository.sendMessage(outboundMessage())
    _ = try await repository.markRecipientDelivered(
      messageId: Self.messageId, recipientDid: Self.carolGroupDid)
    wire.withLock { $0.removeAll() }

    // When
    let everyoneReached = try await repository.resendToFailedRecipients(messageId: Self.messageId)

    // Then
    #expect(everyoneReached == nil)
    #expect(wire.withLock { $0 }.isEmpty)
  }

  @Test("should not replay a message in a group we left")
  func noReplayInAGroupWeLeft() async throws {
    // Given Carol was missed, and then the group closed on this device
    refuse(Self.carolGroupDid)
    _ = try await repository.sendMessage(outboundMessage())
    resetSocket()
    try await harness.db.conversations.updateStatus(
      conversationId: Self.groupId, status: ConversationStatus.closed.rawValue)

    // When
    let listed = try await repository.getFailedMessages()
    let everyoneReached = try await repository.resendToFailedRecipients(messageId: Self.messageId)

    // Then
    #expect(listed.isEmpty)
    #expect(everyoneReached == nil)
    #expect(wire.withLock { $0 }.isEmpty)
  }

  @Test("should leave out of the outbox a message older than our membership")
  func leaveOutAMessageOlderThanOurMembership() async throws {
    // Given Carol was missed by a message sent before we left, and we joined again since
    refuse(Self.carolGroupDid)
    _ = try await repository.sendMessage(outboundMessage())
    _ = try await harness.db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.groupId, groupDid: "did:key:zOurNewGroupDid000000", displayName: "Alice",
        isSelf: true, addedAt: 3_000))

    // Then
    #expect(try await repository.getFailedMessages().isEmpty)
  }

  // MARK: - An attempt cut short after its claim

  @Test("should fail the rows a first send claimed when a cancellation lands on the claim")
  func failTheClaimedRowsOnACancellation() async throws {
    // Given the rows are written in SENDING, and the task is cancelled right after
    givenCancellationAtTheFirstPack()

    // When
    let thrown = await outcome { [repository] in try await repository.sendMessage(outboundMessage())
    }

    // Then no row is left in SENDING, and the first Retry sends to every recipient
    #expect(throws: CancellationError.self) { try thrown.get() }
    #expect(wire.withLock { $0 }.isEmpty)
    #expect(
      try await recipientStatuses() == [
        Self.bobGroupDid: MessageRecipientStatus.failed.rawValue,
        Self.carolGroupDid: MessageRecipientStatus.failed.rawValue,
      ])
    #expect(try await storedStatus() == MessageStatus.failed.rawValue)
    #expect(try await repository.getFailedMessages().map(\.id) == [Self.messageId])

    harness.navia.answer { pack in "\(pack.id)>\(pack.to)" }
    let retried = try await repository.resendMessage(messageId: Self.messageId)

    #expect(retried?.status == .sent)
    #expect(
      wire.withLock { $0 } == [
        "\(Self.messageId)>\(Self.bobGroupDid)", "\(Self.messageId)>\(Self.carolGroupDid)",
      ])
  }

  @Test("should fail the rows a first send claimed when an exception lands on the claim")
  func failTheClaimedRowsOnAnError() async throws {
    // Given the rows are written in SENDING, and the next write to them fails
    try await harness.db.failWrites(
      "sent", on: "message_recipients", event: "UPDATE OF status", when: "NEW.status = 'SENT'",
      message: "disk I/O error")

    // When
    let result = try await repository.sendMessage(outboundMessage())

    // Then
    #expect(result.status == .failed)
    #expect(
      try await recipientStatuses() == [
        Self.bobGroupDid: MessageRecipientStatus.failed.rawValue,
        Self.carolGroupDid: MessageRecipientStatus.failed.rawValue,
      ])
  }

  @Test("should fail the row a replay claimed when a cancellation lands on the claim")
  func failTheRowAReplayClaimedOnACancellation() async throws {
    // Given Carol was missed, and the task of the replay is cancelled right after its claim of
    // her row
    refuse(Self.carolGroupDid)
    _ = try await repository.sendMessage(outboundMessage())
    resetSocket()
    givenCancellationAtTheFirstPack()

    // When
    let thrown = await outcome { [repository] in
      try await repository.resendToFailedRecipients(messageId: Self.messageId)
    }

    // Then her row is FAILED again, the message stays SENT, and the outbox still owes her
    #expect(throws: CancellationError.self) { try thrown.get() }
    #expect(wire.withLock { $0 }.isEmpty)
    #expect(
      try await recipientStatuses()[Self.carolGroupDid] == MessageRecipientStatus.failed.rawValue)
    #expect(try await storedStatus() == MessageStatus.sent.rawValue)
    #expect(try await repository.getFailedMessages().map(\.id) == [Self.messageId])
  }

  // MARK: - A FAILED message that has rows

  @Test(
    "should resend a FAILED message only to its failed recipients who are members, not to newcomers"
  )
  func resendOnlyToFailedMembersNotNewcomers() async throws {
    // Given every copy failed, Bob's receipt then proved his arrived, and David joined since
    refuse(Self.bobGroupDid, Self.carolGroupDid)
    _ = try await repository.sendMessage(outboundMessage())
    _ = try await repository.markRecipientDelivered(
      messageId: Self.messageId, recipientDid: Self.bobGroupDid)
    try await givenMember(Self.davidGroupDid)
    resetSocket()

    // When
    let result = try await repository.resendMessage(messageId: Self.messageId)

    // Then only Carol was sent it, and Bob's confirmation makes the message DELIVERED
    #expect(wire.withLock { $0 } == ["\(Self.messageId)>\(Self.carolGroupDid)"])
    #expect(result?.status == .delivered)
    #expect(try await recipientStatuses()[Self.davidGroupDid] == nil)
  }

  @Test(
    "should settle a resent FAILED message SENT from an earlier recipient when this attempt reaches none"
  )
  func settleSentFromAnEarlierRecipient() async throws {
    // Given an attempt cancelled after Bob's copy left, so the message went FAILED with his row
    // SENT
    try await harness.db.store(outboundMessage().withStatus(.failed))
    try await harness.db.messages.insertRecipients([
      recipientRow(Self.bobGroupDid, .sent), recipientRow(Self.carolGroupDid, .failed),
    ])
    refuse(Self.carolGroupDid)

    // When
    let result = try await repository.resendMessage(messageId: Self.messageId)

    // Then the message reached Bob before, so it is SENT, and Carol is still owed
    #expect(result?.status == .sent)
    #expect(try await repository.getFailedMessages().map(\.id) == [Self.messageId])
  }

  // MARK: - Messages sent before v11

  @Test(
    "should resend a copy that left after what its peer holds, whatever its status, and none that left before it"
  )
  func resendOfHistoryBoundsACopyByWhatThePeerHolds() async throws {
    // Given Bob's copy SENT and Carol's DELIVERED, both left a minute ago
    let now = harness.wallClock.currentTimeMillis
    try await harness.db.store(
      message(
        Self.messageId, in: Self.groupId, from: Self.ourGroupDid, content: "zdravo svima",
        at: now - 60_000, status: .sent))
    try await harness.db.messages.insertRecipients([
      recipientRow(Self.bobGroupDid, .sent), recipientRow(Self.carolGroupDid, .delivered),
    ])

    // When Bob's sessions are reset and he holds everything up to 90 seconds ago, and Carol's up
    // to half a minute ago
    try await repository.resendUndelivered(
      ourDid: Self.ourGroupDid, peerDid: Self.bobGroupDid, haveUntil: now - 90_000)
    try await repository.resendUndelivered(
      ourDid: Self.ourGroupDid, peerDid: Self.carolGroupDid, haveUntil: now - 30_000)

    // Then the copy that left after Bob's cut-off goes again, and Carol's, which she holds, does not
    #expect(wire.withLock { $0 } == ["\(Self.messageId)>\(Self.bobGroupDid)"])
    #expect(
      try await recipientStatuses()[Self.carolGroupDid] == MessageRecipientStatus.delivered.rawValue
    )
  }

  @Test("should resend a delivered copy newer than have_until")
  func resendOfHistoryCoversADeliveredCopyPastHaveUntil() async throws {
    let now = harness.wallClock.currentTimeMillis
    try await harness.db.store(
      message(
        Self.messageId, in: Self.groupId, from: Self.ourGroupDid, content: "zdravo svima",
        at: now - 10_000, status: .delivered))
    try await harness.db.messages.insertRecipients([
      recipientRow(Self.bobGroupDid, .delivered)
    ])

    try await repository.resendUndelivered(
      ourDid: Self.ourGroupDid, peerDid: Self.bobGroupDid, haveUntil: now - 30_000)

    #expect(wire.withLock { $0 } == ["\(Self.messageId)>\(Self.bobGroupDid)"])
  }

  @Test("should not resend a SENT copy older than the newest one the peer holds as delivered")
  func resendSkipsSentCopiesOlderThanTheLastDelivered() async throws {
    // Given receipts held back, so Bob's copies of the first two messages are still SENT, while
    // his copy of the third is delivered
    let now = harness.wallClock.currentTimeMillis
    for (id, age, status) in [
      ("m-old", 90_000, MessageStatus.sent), ("m-held", 60_000, .delivered),
      ("m-new", 10_000, .sent),
    ] as [(String, Int64, MessageStatus)] {
      try await harness.db.store(
        message(
          id, in: Self.groupId, from: Self.ourGroupDid, content: "zdravo svima", at: now - age,
          status: status))
      try await harness.db.messages.insertRecipients([
        MessageRecipientRecord(
          messageId: id, recipientDid: Self.bobGroupDid,
          status: status == .delivered ? "DELIVERED" : "SENT", updatedAt: now)
      ])
    }

    // When Bob's session changes
    try await repository.resendUndelivered(
      ourDid: Self.ourGroupDid, peerDid: Self.bobGroupDid, haveUntil: nil)

    // Then only the copy newer than his last proof goes again
    #expect(wire.withLock { $0 } == ["m-new>\(Self.bobGroupDid)"])
  }

  @Test("should carry the message's own time in a copy of a resend of history")
  func resendOfHistoryCarriesTheOwnTimeInAGroup() async throws {
    let now = harness.wallClock.currentTimeMillis
    try await harness.db.store(
      message(
        Self.messageId, in: Self.groupId, from: Self.ourGroupDid, content: "zdravo svima",
        at: now - 60_000, status: .sent))
    try await harness.db.messages.insertRecipients([recipientRow(Self.bobGroupDid, .sent)])

    try await repository.resendUndelivered(
      ourDid: Self.ourGroupDid, peerDid: Self.bobGroupDid, haveUntil: nil)

    let pack = try #require(harness.navia.chatPacks.first)
    #expect(pack.envelope.optLong("sent_at") == now - 60_000)
  }

  @Test("should leave a SENT message without rows alone")
  func leaveASentMessageWithoutRowsAlone() async throws {
    // Given a message sent before the table existed
    try await harness.db.store(outboundMessage().withStatus(.sent))

    // When
    let listed = try await repository.getFailedMessages()
    let replayed = try await repository.resendToFailedRecipients(messageId: Self.messageId)
    let receipt = try await repository.markRecipientDelivered(
      messageId: Self.messageId, recipientDid: Self.bobGroupDid)

    // Then nothing is owed, sent or moved, and no row is made up
    #expect(listed.isEmpty)
    #expect(replayed == nil)
    #expect(!receipt)
    #expect(harness.navia.packs.isEmpty)
    #expect(try await recipientStatuses().isEmpty)
    #expect(try await storedStatus() == MessageStatus.sent.rawValue)
  }

  @Test("should resend a FAILED message without rows to every member, as before")
  func resendAFailedMessageWithoutRowsToEveryMember() async throws {
    // Given a message that failed before the table existed
    try await harness.db.store(outboundMessage().withStatus(.failed))

    // When
    let result = try await repository.resendMessage(messageId: Self.messageId)

    // Then
    #expect(result?.status == .sent)
    #expect(harness.navia.chatPacks.allSatisfy { $0.from == Self.ourGroupDid })
    #expect(harness.navia.chatPacks.map(\.to) == [Self.bobGroupDid, Self.carolGroupDid])
  }

  // MARK: - The stale sweep and the delete

  @Test("should fail recipient rows a process death left in SENDING under a SENT message")
  func failRowsLeftInSendingUnderASentMessage() async throws {
    // Given a replay to Carol that died after claiming her row
    try await harness.db.store(outboundMessage().withStatus(.sent))
    try await harness.db.messages.insertRecipients([
      recipientRow(Self.bobGroupDid, .sent), recipientRow(Self.carolGroupDid, .sending),
    ])

    // When
    let settled = try await repository.failStaleSendingMessages(olderThan: 10_000)

    // Then her row is FAILED again, owed by the outbox; only messages are counted
    #expect(settled == 0)
    #expect(
      try await recipientStatuses()[Self.carolGroupDid] == MessageRecipientStatus.failed.rawValue)
    #expect(try await repository.getFailedMessages().map(\.id) == [Self.messageId])
  }

  @Test("should fail the recipient rows of a message stranded in SENDING with it")
  func failTheRowsOfAStrandedMessageWithIt() async throws {
    // Given a fan-out that died with the message and Carol's row still SENDING
    try await harness.db.store(outboundMessage())
    try await harness.db.messages.insertRecipients([
      recipientRow(Self.bobGroupDid, .sent),
      recipientRow(Self.carolGroupDid, .sending, updatedAt: 50_000),
    ])

    // When the sweep's bound is past the message but not past the row
    let settled = try await repository.failStaleSendingMessages(olderThan: 10_000)

    // Then
    #expect(settled == 1)
    #expect(try await storedStatus() == MessageStatus.failed.rawValue)
    #expect(
      try await recipientStatuses()[Self.carolGroupDid] == MessageRecipientStatus.failed.rawValue)
  }

  @Test("should delete the recipient rows with their message")
  func deleteTheRowsWithTheirMessage() async throws {
    // Given
    _ = try await repository.sendMessage(outboundMessage())

    // When
    let stored = try #require(try await harness.db.messages.getMessageById(Self.messageId))
    try await harness.db.messages.deleteMessage(stored)

    // Then
    #expect(try await harness.db.messages.getRecipients(Self.messageId).isEmpty)
  }

  // MARK: - Helpers

  private func refuse(_ recipientDids: String...) {
    refused.withLock { $0.formUnion(recipientDids) }
  }

  /// Takes the socket's refusals back and forgets what it took so far.
  private func resetSocket() {
    refused.withLock { $0.removeAll() }
    wire.withLock { $0.removeAll() }
  }

  /// Cancels the task of the send at its first pack, which then throws `CancellationError`: the
  /// first step after the claim that a cancellation reaches.
  private func givenCancellationAtTheFirstPack() {
    harness.navia.answer { _ in
      cancelCurrentTask()
      throw CancellationError()
    }
  }

  private func recipientStatuses() async throws -> [String: String] {
    try await harness.db.recipientStatuses(Self.messageId)
  }

  private func storedStatus() async throws -> String? {
    try await harness.db.status(of: Self.messageId)
  }

  private func recipientRow(
    _ recipientDid: String, _ status: MessageRecipientStatus, updatedAt: Int64 = sentAt
  ) -> MessageRecipientRecord {
    MessageRecipientRecord(
      messageId: Self.messageId, recipientDid: recipientDid, status: status.rawValue,
      updatedAt: updatedAt)
  }

  private func markLeft(_ groupDid: String) async throws {
    _ = try await harness.db.groupMembers.markLeft(
      groupId: Self.groupId, groupDid: groupDid, leftAt: 2_000,
      reason: GroupMemberLeftReason.left.rawValue)
  }

  private func givenGroup(_ memberDids: String...) async throws {
    try await harness.db.insert(
      conversationRecord(
        id: Self.groupId, type: .group, name: "Group",
        participants: [participant(Self.ourGroupDid, "Alice", isCurrentUser: true)]
          + memberDids.map { participant($0, "Peer", isCurrentUser: false) }))
    _ = try await harness.db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.groupId, groupDid: Self.ourGroupDid, displayName: "Alice", isSelf: true,
        addedAt: Self.joinedAt))
    for memberDid in memberDids { try await givenMember(memberDid) }
  }

  private func givenNoMembers() async throws {
    for did in [Self.bobGroupDid, Self.carolGroupDid] {
      try await harness.db.groupMembers.deleteMemberByDid(groupId: Self.groupId, groupDid: did)
    }
  }

  private func nonce(of groupDid: String) -> String { "nonce-\(groupDid)" }

  /// An invite of ours, still unanswered, to the contact who answers from `groupDid`.
  private func givenInvite(_ groupDid: String, createdAt: Int64) async throws {
    try await harness.db.groupInvites.insertGroupInvite(
      GroupInviteRecord(
        id: "invite-\(groupDid)", groupId: Self.groupId, inviteePairwiseDid: "pairwise-\(groupDid)",
        inviterGroupDid: Self.ourGroupDid, nonce: nonce(of: groupDid), contactName: "Contact",
        createdAt: createdAt, status: GroupInviteStatus.pending.rawValue))
  }

  /// The invite to `groupDid` accepted `at`, the way an accept records it: the member's row and
  /// the invite's link to it.
  private func givenAccepted(_ groupDid: String, at: Int64) async throws {
    try await harness.db.groupInvites.updateInviteStatusByNonce(
      nonce: nonce(of: groupDid), status: GroupInviteStatus.accepted.rawValue)
    _ = try await harness.db.groupInvites.recordAccepterGroupDid(
      nonce: nonce(of: groupDid), accepterGroupDid: groupDid)
    _ = try await harness.db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.groupId, groupDid: groupDid, displayName: "Member", addedAt: at,
        addedByDid: Self.ourGroupDid))
  }

  private func givenMember(_ groupDid: String) async throws {
    _ = try await harness.db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.groupId, groupDid: groupDid, displayName: "Member", addedAt: Self.joinedAt,
        addedByDid: Self.ourGroupDid))
  }

  private func outboundMessage() -> Message {
    message(
      Self.messageId, in: Self.groupId, from: Self.ourGroupDid, content: "zdravo svima",
      at: Self.sentAt)
  }
}
