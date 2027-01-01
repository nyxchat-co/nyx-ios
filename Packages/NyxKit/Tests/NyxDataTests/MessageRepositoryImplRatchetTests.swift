import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// What the outbox does while the pair has no Olm session yet, and when the session exists or was
/// lost (navia's `docs/protocol.md`): ported from nyx-android's
/// `MessageRepositoryImplOutboxTest` and `MessageRepositoryImplRecipientDeliveryTest` ratchet cases.
///
/// A message to a pair with no session stays SENDING: not failed, no retry spent, and the stale
/// sweep leaves it alone for a week. A group copy waits as `AWAITING_SESSION`. The session's arrival
/// sends what waited, and a lost session's peer is sent again what it has not confirmed, under the
/// same ids.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplRatchetTests {
  static let directId = "direct-conversation-1"
  static let groupId = "group-uuid-1"
  static let messageId = "message-uuid-1"
  static let ourDid = "did:key:zOurPairwise000000000"
  static let bobDid = "did:key:zBobPairwise000000000"
  static let ourGroupDid = "did:key:zOurGroupDid000000000"
  static let bobGroupDid = "did:key:zBobGroupDid000000000"
  static let carolGroupDid = "did:key:zCarolGroupDid0000000"
  static let sentAt: Int64 = 1_000

  let harness: MessageHarness
  let wire = OSAllocatedUnfairLock(initialState: [String]())

  init() async throws {
    harness = try MessageHarness(wallMillis: 5_000)
    let db = harness.db
    let wire = wire
    harness.navia.answer { pack in "\(pack.id)>\(pack.to)" }
    harness.socket.stub {
      $0.sendRouted = { routed in wire.withLock { $0.append(routed.frame) } }
    }
    harness.groups.stub {
      $0.getOurGroupDid = { groupId in groupId == Self.groupId ? Self.ourGroupDid : nil }
      $0.getOtherMemberDids = { groupId in
        try await db.groupMembers.getOtherMemberDids(groupId: groupId)
      }
    }
    try await harness.db.insert(
      conversationRecord(
        id: Self.directId, name: "Bob",
        participants: [
          participant(Self.ourDid, "Alice", isCurrentUser: true),
          participant(Self.bobDid, "Bob", isCurrentUser: false),
        ]))
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  /// The wall clock at `millis` since 1970.
  private func setNow(_ millis: Int64) {
    harness.wallClock.setWall(Date(timeIntervalSince1970: Double(millis) / 1_000))
  }

  private func directMessage(
    _ id: String = messageId, at timestamp: Int64 = sentAt, status: MessageStatus = .sending
  ) -> Message {
    message(
      id, in: Self.directId, from: Self.ourDid, content: "zdravo", at: timestamp, status: status)
  }

  private func givenGroup() async throws {
    try await harness.db.insert(
      conversationRecord(
        id: Self.groupId, type: .group, name: "Group",
        participants: [
          participant(Self.ourGroupDid, "Alice", isCurrentUser: true),
          participant(Self.bobGroupDid, "Bob", isCurrentUser: false),
          participant(Self.carolGroupDid, "Carol", isCurrentUser: false),
        ]))
    _ = try await harness.db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.groupId, groupDid: Self.ourGroupDid, displayName: "Alice", isSelf: true,
        addedAt: 500))
    for did in [Self.bobGroupDid, Self.carolGroupDid] {
      _ = try await harness.db.groupMembers.insertMember(
        GroupMemberRecord(
          groupId: Self.groupId, groupDid: did, displayName: "Member", addedAt: 500,
          addedByDid: Self.ourGroupDid))
    }
  }

  private func groupMessage() -> Message {
    message(
      Self.messageId, in: Self.groupId, from: Self.ourGroupDid, content: "zdravo svima",
      at: Self.sentAt)
  }

  // MARK: - A direct message with no session

  @Test("should keep a message SENDING when the pair has no Olm session yet")
  func keepsTheMessageSending() async throws {
    harness.navia.setAwaitingSession(from: Self.ourDid, to: Self.bobDid)

    let result = try await repository.sendMessage(directMessage())

    // Not failed and no retry spent: it waits for the session
    #expect(result.status == .sending)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sending.rawValue)
    #expect(try await repository.getFailedMessages().isEmpty)
    #expect(wire.withLock { $0 }.isEmpty)
  }

  @Test("should start the timer of a message at the send when it waits for an Olm session")
  func waitingMessageStartsItsClock() async throws {
    #expect(
      try await harness.db.conversations.updateDisappear(
        conversationId: Self.directId, secs: 3_600, rev: 1, expectedSecs: 0, expectedRev: 0) == 1)
    harness.navia.setAwaitingSession(from: Self.ourDid, to: Self.bobDid)
    let before = Int64(Date().timeIntervalSince1970 * 1000)

    _ = try await repository.sendMessage(directMessage())

    let expiresAt = try #require(
      try await harness.db.messages.getMessageById(Self.messageId)?.expiresAt)
    #expect((before - 1_000 + 3_600_000)...(before + 5_000 + 3_600_000) ~= expiresAt)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sending.rawValue)
  }

  @Test("should leave a message waiting for an Olm session to the session, not the stale sweep")
  func staleSweepLeavesAWaitingMessage() async throws {
    harness.navia.setAwaitingSession(from: Self.ourDid, to: Self.bobDid)
    _ = try await repository.sendMessage(directMessage())

    let settled = try await repository.failStaleSendingMessages(olderThan: .max)

    #expect(settled == 0)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sending.rawValue)
  }

  @Test("should never fail a message for the time it has waited for an Olm session")
  func staleSweepNeverEndsTheWait() async throws {
    harness.navia.setAwaitingSession(from: Self.ourDid, to: Self.bobDid)
    _ = try await repository.sendMessage(directMessage())
    harness.wallClock.advance(by: .seconds(365 * 24 * 60 * 60))

    #expect(try await repository.failStaleSendingMessages(olderThan: .max) == 0)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sending.rawValue)
  }

  @Test("should show a message that waits for an Olm session as sent")
  func showsAWaitingMessageAsSent() async throws {
    harness.navia.setAwaitingSession(from: Self.ourDid, to: Self.bobDid)
    let message = try await repository.sendMessage(directMessage())

    var window = repository.getMessageWindow(
      conversationId: message.conversationId, limit: 5
    ).makeAsyncIterator()

    #expect(try await window.next()?.messages.map(\.status) == [.sent])
  }

  @Test(
    "should show a message this linked device holds back until its contact can know it as sending")
  func showsAHeldBackMessageAsSending() async throws {
    try await harness.db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "l-ours",
        linkPeerDid: "l-peer"))
    let heard = OSAllocatedUnfairLock(initialState: false)
    let introductions = Introductions(
      directory: harness.db.devices,
      requests: { fatalError("nothing is asked of the main device") }, atMaximum: { false },
      heard: { _, _ in heard.withLock { $0 } }, chatOf: { _, _ in Self.directId },
      changed: { _ in })
    repository.setIntroductions { introductions }
    harness.navia.setAwaitingSession(from: Self.ourDid, to: Self.bobDid)
    let message = try await repository.sendMessage(directMessage())

    for (known, shown) in [(false, MessageStatus.sending), (true, MessageStatus.sent)] {
      heard.withLock { $0 = known }
      var window = repository.getMessageWindow(
        conversationId: message.conversationId, limit: 5
      ).makeAsyncIterator()

      #expect(try await window.next()?.messages.map(\.status) == [shown], "known \(known)")
    }
  }

  @Test("should fail a message still waiting in a chat that was closed, and not show it as sent")
  func failsAWaitingMessageOfAClosedChat() async throws {
    harness.navia.setAwaitingSession(from: Self.ourDid, to: Self.bobDid)
    let message = try await repository.sendMessage(directMessage())
    try await harness.db.conversations.updateStatus(
      conversationId: message.conversationId, status: ConversationStatus.closed.rawValue)

    _ = try await repository.failStaleSendingMessages(olderThan: .max)

    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.failed.rawValue)
  }

  @Test("should send what waited for a session once the session exists")
  func sessionArrivalSendsTheQueue() async throws {
    harness.navia.setAwaitingSession(from: Self.ourDid, to: Self.bobDid)
    _ = try await repository.sendMessage(directMessage())
    harness.navia.setAwaitingSession(from: Self.ourDid, to: Self.bobDid, false)

    try await repository.flushAwaitingSession(ourDid: Self.ourDid, peerDid: Self.bobDid)

    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sent.rawValue)
    #expect(wire.withLock { $0 } == ["\(Self.messageId)>\(Self.bobDid)"])
  }

  @Test(
    "should list the pair a message waits on for the connect sweep, and nothing once it is sent")
  func listsThePairAwaitingASession() async throws {
    harness.navia.setAwaitingSession(from: Self.ourDid, to: Self.bobDid)
    _ = try await repository.sendMessage(directMessage())

    #expect(
      try await repository.pairsAwaitingSession()
        == [RatchetPair(ourDid: Self.ourDid, peerDid: Self.bobDid)])

    harness.navia.setAwaitingSession(from: Self.ourDid, to: Self.bobDid, false)
    try await repository.flushAwaitingSession(ourDid: Self.ourDid, peerDid: Self.bobDid)

    #expect(try await repository.pairsAwaitingSession().isEmpty)
  }

  // MARK: - A group copy with no session

  @Test(
    "should hold the copy of a member with no session as AWAITING_SESSION, and the message goes SENT for the rest"
  )
  func holdsTheCopyOfAMemberWithNoSession() async throws {
    try await givenGroup()
    harness.navia.setAwaitingSession(from: Self.ourGroupDid, to: Self.carolGroupDid)

    let result = try await repository.sendMessage(groupMessage())

    #expect(result.status == .sent)
    #expect(
      try await harness.db.recipientStatuses(Self.messageId) == [
        Self.bobGroupDid: MessageRecipientStatus.sent.rawValue,
        Self.carolGroupDid: MessageRecipientStatus.awaitingSession.rawValue,
      ])
    #expect(wire.withLock { $0 } == ["\(Self.messageId)>\(Self.bobGroupDid)"])
  }

  @Test("should keep a group message SENDING, not FAILED, while every copy waits for a session")
  func keepsAGroupMessageSendingWhileEveryCopyWaits() async throws {
    try await givenGroup()
    harness.navia.setAwaitingSession(from: Self.ourGroupDid, to: Self.bobGroupDid)
    harness.navia.setAwaitingSession(from: Self.ourGroupDid, to: Self.carolGroupDid)

    let result = try await repository.sendMessage(groupMessage())

    #expect(result.status == .sending)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sending.rawValue)
    #expect(try await repository.getFailedMessages().isEmpty)
  }

  @Test("should send a waiting copy when its session exists, and list its pair until then")
  func sendsAWaitingCopyWhenItsSessionExists() async throws {
    try await givenGroup()
    harness.navia.setAwaitingSession(from: Self.ourGroupDid, to: Self.carolGroupDid)
    _ = try await repository.sendMessage(groupMessage())
    #expect(
      try await repository.pairsAwaitingSession()
        == [RatchetPair(ourDid: Self.ourGroupDid, peerDid: Self.carolGroupDid)])
    harness.navia.setAwaitingSession(from: Self.ourGroupDid, to: Self.carolGroupDid, false)

    try await repository.flushAwaitingSession(
      ourDid: Self.ourGroupDid, peerDid: Self.carolGroupDid)

    #expect(
      try await harness.db.recipientStatuses(Self.messageId) == [
        Self.bobGroupDid: MessageRecipientStatus.sent.rawValue,
        Self.carolGroupDid: MessageRecipientStatus.sent.rawValue,
      ])
    #expect(try await repository.pairsAwaitingSession().isEmpty)
    #expect(
      wire.withLock { $0 }.sorted() == [
        "\(Self.messageId)>\(Self.bobGroupDid)", "\(Self.messageId)>\(Self.carolGroupDid)",
      ])
  }

  // MARK: - Resending after a session was lost

  @Test(
    "should resend only the SENT messages newer than the last delivered one when the peer names no have_until, under the same id"
  )
  func resendsOnlyWhatWasSent() async throws {
    try await harness.db.store(directMessage("sent-1", at: 5_000, status: .sent))
    try await harness.db.store(directMessage("delivered-1", at: 3_000, status: .delivered))
    try await harness.db.store(directMessage("failed-1", at: 4_000, status: .failed))
    setNow(10_000)

    try await repository.resendUndelivered(
      ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: nil)

    #expect(wire.withLock { $0 } == ["sent-1>\(Self.bobDid)"])
    // The rows did not move
    #expect(try await harness.db.status(of: "sent-1") == MessageStatus.sent.rawValue)
  }

  @Test(
    "should resend a SENT message only past the last delivered one, and a delivered one only past have_until"
  )
  func resendsWhatIsNotDeliveredAndWhatIsPastHaveUntil() async throws {
    try await harness.db.store(directMessage("old-1", at: 2_000, status: .sent))
    try await harness.db.store(directMessage("held-1", at: 3_000, status: .delivered))
    try await harness.db.store(directMessage("mid-1", at: 6_000, status: .delivered))
    try await harness.db.store(directMessage("read-1", at: 7_000, status: .read))
    try await harness.db.store(directMessage("new-1", at: 8_000, status: .sent))
    setNow(10_000)

    try await repository.resendUndelivered(
      ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: 5_000)

    #expect(
      wire.withLock { $0 }.sorted() == [
        "mid-1>\(Self.bobDid)", "new-1>\(Self.bobDid)", "read-1>\(Self.bobDid)",
      ])
  }

  @Test(
    "should resend a SENT message that left after have_until even when a later message was delivered"
  )
  func resendsSentPastHaveUntilWhateverWasDeliveredLater() async throws {
    try await harness.db.store(directMessage("before-1", at: 4_000, status: .sent))
    try await harness.db.store(directMessage("after-1", at: 6_000, status: .sent))
    try await harness.db.store(directMessage("delivered-1", at: 8_000, status: .delivered))
    setNow(10_000)

    try await repository.resendUndelivered(
      ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: 5_000)

    #expect(
      wire.withLock { $0 }.sorted() == ["after-1>\(Self.bobDid)", "delivered-1>\(Self.bobDid)"])
  }

  @Test(
    "should resend a SENT message composed before the last delivered one but taken after it, and not one that left before"
  )
  func resendsBySentTimeNotComposeTime() async throws {
    // Given a delivered message that left at 6,000, a message composed earlier that left after it,
    // and one composed earlier that left before it
    try await harness.db.store(directMessage("held-1", at: 5_000, status: .delivered))
    try await harness.db.store(directMessage("late-1", at: 4_000, status: .sent))
    try await harness.db.store(directMessage("early-1", at: 3_000, status: .sent))
    try await harness.db.execute("UPDATE messages SET sent_at = 6000 WHERE id = 'held-1'")
    try await harness.db.execute("UPDATE messages SET sent_at = 7000 WHERE id = 'late-1'")
    try await harness.db.execute("UPDATE messages SET sent_at = 5500 WHERE id = 'early-1'")
    setNow(10_000)

    try await repository.resendUndelivered(
      ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: nil)

    #expect(wire.withLock { $0 } == ["late-1>\(Self.bobDid)"])
  }

  @Test("should never resend a message that was deleted")
  func resendsNoDeletedMessage() async throws {
    try await harness.db.store(directMessage("kept-1", at: 2_000, status: .sent))
    try await harness.db.store(directMessage("gone-1", at: 3_000, status: .sent))
    try await harness.db.execute("UPDATE messages SET deleted_at = 4000 WHERE id = 'gone-1'")
    setNow(10_000)

    try await repository.resendUndelivered(
      ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: nil)

    #expect(wire.withLock { $0 } == ["kept-1>\(Self.bobDid)"])
  }

  @Test(
    "should carry the message's own time in a resend of history and an outbox replay, not a first send"
  )
  func resendCarriesTheOwnTime() async throws {
    try await harness.db.store(directMessage("sent-1", at: 2_000, status: .sent))
    try await harness.db.store(directMessage("failed-1", at: 3_000, status: .failed))
    setNow(10_000)

    try await repository.resendUndelivered(
      ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: nil)
    _ = try await repository.resendMessage(messageId: "failed-1")
    _ = try await repository.sendMessage(directMessage("first-1", at: 4_000))

    // The resend of history and the outbox replay name the time the message was written at; a
    // first send leaves it out, and the receiver stamps it with the mediator's time
    let packs = harness.navia.chatPacks
    #expect(packs.map(\.id) == ["sent-1", "failed-1", "first-1"])
    #expect(packs[0].envelope.optLong("sent_at") == 2_000)
    #expect(packs[1].envelope.optLong("sent_at") == 3_000)
    #expect(packs[2].envelope["sent_at"] == nil)
  }

  @Test("should leave the time a message was written out of the user's Retry")
  func retryCarriesNoOwnTime() async throws {
    try await harness.db.store(directMessage("failed-1", at: 3_000, status: .failed))
    setNow(10_000)

    _ = try await repository.resendMessage(messageId: "failed-1", byUser: true)

    // Retried days later, it is filed when it arrives, where it is seen
    let packs = harness.navia.chatPacks
    #expect(packs.map(\.id) == ["failed-1"])
    #expect(packs[0].envelope["sent_at"] == nil)
  }

  @Test("should report a resend of history that the mediator did not take, so it stays owed")
  func resendOfHistoryThrowsWhenACopyIsNotTaken() async throws {
    struct Refused: Error {}
    harness.socket.stub { $0.sendRouted = { _ in throw Refused() } }
    try await harness.db.store(directMessage("sent-1", at: 2_000, status: .sent))
    setNow(10_000)

    await #expect(throws: ResendIncompleteError.self) {
      try await repository.resendUndelivered(
        ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: nil)
    }
    #expect(try await harness.db.status(of: "sent-1") == MessageStatus.sent.rawValue)
  }

  @Test(
    "should leave a SENT message the mediator refuses for good SENT and call it no debt, while a limit or a lost socket leaves it owed",
    arguments: [
      (answer: MediatorNackedError(code: .invalid, retryAfterSeconds: nil), owed: false),
      (answer: MediatorNackedError(code: .forbidden, retryAfterSeconds: nil), owed: false),
      (answer: MediatorNackedError(code: .rateLimited, retryAfterSeconds: 30), owed: true),
    ])
  func refusedForGoodStaysSentAndTransientIsOwed(
    answer: MediatorNackedError, owed: Bool
  ) async throws {
    harness.socket.stub { $0.sendRouted = { _ in throw answer } }
    try await harness.db.store(directMessage("sent-1", at: 2_000, status: .sent))
    setNow(10_000)

    do {
      try await repository.resendUndelivered(
        ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: nil)
      #expect(!owed, "a transient failure must stay owed")
    } catch is ResendIncompleteError {
      #expect(owed, "a permanent refusal must not stay owed")
    }

    // The peer may hold the message already: a refused copy never shows it failed
    #expect(try await harness.db.status(of: "sent-1") == MessageStatus.sent.rawValue)
  }

  @Test(
    "should resend only what the mediator did not take when an earlier pass of the same debt fell short"
  )
  func laterPassSkipsWhatWasAcknowledged() async throws {
    struct Down: Error {}
    let down = OSAllocatedUnfairLock(initialState: true)
    harness.navia.answer { pack in "\(pack.id)>\(pack.to)" }
    harness.socket.stub {
      $0.sendRouted = { [wire] routed in
        if routed.frame.hasPrefix("b-1"), down.withLock({ $0 }) { throw Down() }
        wire.withLock { $0.append(routed.frame) }
      }
    }
    try await harness.db.store(directMessage("a-1", at: 2_000, status: .sent))
    try await harness.db.store(directMessage("b-1", at: 3_000, status: .sent))
    setNow(10_000)

    await #expect(throws: ResendIncompleteError.self) {
      try await repository.resendUndelivered(
        ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: nil)
    }
    #expect(wire.withLock { $0 } == ["a-1>\(Self.bobDid)"])

    down.withLock { $0 = false }
    try await repository.resendUndelivered(
      ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: nil)

    #expect(wire.withLock { $0 } == ["a-1>\(Self.bobDid)", "b-1>\(Self.bobDid)"])
  }

  @Test("should lift a have_until older than the window to the window's edge")
  func liftsAnOldHaveUntilToTheWindow() async throws {
    let now: Int64 = 100 * 86_400_000
    let edge = now - AppConstants.Ratchet.resendMaxAge.wholeMilliseconds
    try await harness.db.store(directMessage("past-1", at: edge - 1, status: .sent))
    try await harness.db.store(directMessage("inside-1", at: edge + 1, status: .sent))
    setNow(now)

    try await repository.resendUndelivered(
      ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: 1)

    #expect(wire.withLock { $0 } == ["inside-1>\(Self.bobDid)"])
  }
}
