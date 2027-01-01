import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// Our own side of `group-leave` (`docs/protocols/groups.md`, "Leaving and removal"), from the
/// leave to the rows and the frames. Ported from nyx-android's `GroupRepositoryImplOwnLeaveTest`.
///
/// The real `GroupRepositoryImpl` runs over a real database, because what matters is what the
/// tables hold afterwards: one transaction closes the conversation, queues the leave for every
/// current member other than us with the group DID we leave from, cancels our unanswered invites,
/// and deletes every current member row of the group, ours included, keeping the tombstones of
/// members who left before us. The closing advertise follows, and the frames go from that DID to
/// each member, a row going only once its frame was handed to the socket; the rest wait for
/// `resendPendingLeave`. A caller cancelled meanwhile stops neither.
///
/// Afterwards nothing from the group's DIDs finds the group any more, so messages, rosters and
/// leaves from them are dropped, and an accept of an invite we sent before leaving is answered with
/// the leave. Joining the group again opens the same conversation, with our old messages still
/// ours and the ones that failed before the leave left out of the outbox.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplOwnLeaveTests {
  static let chatMessageType = "https://example.org/protocols/basic/1.0/message"
  static let groupID = "group-uuid-1"
  static let directID = "direct-bob"
  static let ourGroupDID = "did:key:zOurGroupDid000000000"
  static let ourNewGroupDID = "did:key:zOurGroupDid222222222"
  static let ourPairwiseDID = "did:key:zOurPairwise000000000"
  static let bobPairwiseDID = "did:key:zBobPairwise000000000"
  static let bobGroupDID = "did:key:zBobGroupDid000000000"
  static let carolGroupDID = "did:key:zCarolGroupDid00000000"
  static let daveGroupDID = "did:key:zDaveGroupDid000000000"
  static let erinGroupDID = "did:key:zErinGroupDid000000000"

  var harness: GroupHarness

  init() async throws {
    harness = try GroupHarness()
    // We are in a group with Bob and Carol; Dave was in it and left before us. Bob is still owed a
    // roster, and Erin has an invite of ours she has not answered yet.
    try await givenGroup()
  }

  // MARK: - The transaction

  @Test(
    "should close the group, queue the leave for current members only and delete every current member row"
  )
  func closesTheGroupAndQueuesTheLeave() async throws {
    // Given the socket is down, so nothing goes out and the queue shows what was written
    harness.webSocket.connected = false

    // When
    let result = await harness.repository.leaveGroup(groupId: Self.groupID)

    // Then the leave committed, and Bob and Carol are owed it; Dave, who left already, is not
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 0, queued: 2))
    let queued = try await harness.leaveOutbox.getQueued(groupId: Self.groupID)
    #expect(Set(queued.map(\.recipientDid)) == [Self.bobGroupDID, Self.carolGroupDID])

    // And every row keeps the group DID we left from, since our own member row is gone
    #expect(queued.allSatisfy { $0.ourGroupDid == Self.ourGroupDID })
    #expect(queued.allSatisfy { $0.queuedAt == GroupHarness.now })

    // And every current member row of the group is gone, ours included
    #expect(try await harness.members.getMembersForGroupSnapshot(groupId: Self.groupID).isEmpty)
    #expect(try await harness.members.getSelfMember(groupId: Self.groupID) == nil)

    // And Dave's tombstone stays: it still names his old messages in the chat, the list preview
    // and search, and keeps his DID spoken for on this device
    #expect(
      try await first(harness.repository.getGroupSenders(groupId: Self.groupID))?.map(\.groupDid)
        == [Self.daveGroupDID])
    #expect(
      try await first(harness.repository.getLeftMemberNames())?[Self.groupID]?[Self.daveGroupDID]
        == "Dave")
    #expect(
      try await harness.members.isGroupDidUsedOutside(
        groupDid: Self.daveGroupDID, groupId: "another-group"))

    // And the conversation is CLOSED and still names the senders of its old messages
    let conversation = try await conversation()
    #expect(conversation.status == .closed)
    #expect(
      conversation.participants.map(\.userId)
        == [Self.ourGroupDID, Self.bobGroupDID, Self.carolGroupDID])
    #expect(
      conversation.participants.first { $0.userId == Self.ourGroupDID }?.isCurrentUser == true)

    // And the roster queue went with the group, and our unanswered invite is cancelled
    #expect(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID).isEmpty)
    #expect(try await harness.invites.getPendingInvitesForGroup(groupId: Self.groupID).isEmpty)
    #expect(try await harness.invites.findInviteByNonce("nonce-erin")?.status == "CANCELLED")

    // And nothing was packed or sent
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("should tell the mediator nothing receives on the group DID we left")
  func tellsTheMediatorNothingReceivesOnTheDid() async throws {
    // When
    _ = await harness.repository.leaveGroup(groupId: Self.groupID)

    // Then
    #expect(harness.advertiser.advertisedLater == [Self.ourGroupDID])
  }

  @Test(
    "should advertise and deliver the leave even when the caller is cancelled while it delivers")
  func deliversWhenTheCallerIsCancelled() async throws {
    // Given packing waits until released, as when the reconnect sweep holds the lock
    let sync = RecordingSync()
    harness.repository.setSyncRecorder(sync)
    let packing = TestGate()
    let release = TestGate()
    harness.navia.answerPacks { pack in
      packing.open()
      try await release.wait()
      return Self.packedFor(pack.to)
    }

    // When the chat screen goes away while the first frame is being packed
    let repository = harness.repository
    let caller = Task { await repository.leaveGroup(groupId: Self.groupID) }
    try await packing.wait()
    #expect(
      sync.calls == [
        "leaving \(Self.groupID) erase=false -", "left \(Self.groupID) erase=false -",
      ],
      "told while the group's DID is ours, and owed before the first frame")
    caller.cancel()
    release.open()
    _ = await caller.value

    // Then our other devices are told, the closing advertise was handed over, and both frames still went out
    #expect(harness.advertiser.advertisedLater == [Self.ourGroupDID])
    #expect(harness.sentMessages.contains(Self.packedFor(Self.bobGroupDID)))
    #expect(harness.sentMessages.contains(Self.packedFor(Self.carolGroupDID)))
    #expect(try await harness.leaveOutbox.getQueued(groupId: Self.groupID).isEmpty)
    #expect(sync.calls.last == "flush \(Self.groupID)")
  }

  @Test("should ignore a leave another device made before we joined, and carry out one made since")
  func ignoresAnOldLeaveOfAnotherDevice() async throws {
    let joinedAt = try #require(
      try await harness.members.getSelfMember(groupId: Self.groupID)?.addedAt)

    let sync = RecordingSync()
    harness.repository.setSyncRecorder(sync)

    let old = await harness.repository.leaveGroup(
      groupId: Self.groupID, eraseMine: false, heard: HeardAction(id: "old", at: joinedAt - 1),
      successor: nil)
    #expect(try groupFailure(old).cause is GroupFailure)
    #expect(sync.calls.isEmpty)
    #expect(try await harness.conversations.getConversationById(Self.groupID)?.status == "ACTIVE")

    _ = try groupSuccess(
      await harness.repository.leaveGroup(
        groupId: Self.groupID, eraseMine: false, heard: HeardAction(id: "new", at: joinedAt),
        successor: nil))
  }

  @Test("should finish a leave the app died in, and none of an earlier membership")
  func finishesALeave() async throws {
    let joinedAt = try #require(
      try await harness.members.getSelfMember(groupId: Self.groupID)?.addedAt)
    let sync = RecordingSync()
    harness.repository.setSyncRecorder(sync)
    func queue(at: Int64) {
      sync.leaves.withLock { $0 = [QueuedLeave(groupId: Self.groupID, erase: true, at: at)] }
    }

    queue(at: joinedAt - 1)
    await harness.repository.finishLeaves(from: nil)
    #expect(sync.calls.isEmpty)

    queue(at: joinedAt)
    await harness.repository.finishLeaves(from: nil)
    #expect(
      sync.calls.prefix(2) == [
        "leaving \(Self.groupID) erase=true -", "left \(Self.groupID) erase=true -",
      ])
    #expect(try await harness.conversations.getConversationById(Self.groupID)?.status == "CLOSED")
  }

  private struct EveryMailbox: IsolatedMailboxes {
    func isIsolated(_ ourDid: String) async -> Bool { true }
    func isolatedDid(ofConversation conversationId: String) async throws -> String? { nil }
  }

  @Test("a cut-off leave from a mailbox of its own is finished when that mailbox is up")
  mutating func finishesAMailboxLeaveAtItsLink() async throws {
    harness = try GroupHarness(isolated: EveryMailbox())
    try await givenGroup()
    let joinedAt = try #require(
      try await harness.members.getSelfMember(groupId: Self.groupID)?.addedAt)
    let sync = RecordingSync()
    harness.repository.setSyncRecorder(sync)
    sync.leaves.withLock { $0 = [QueuedLeave(groupId: Self.groupID, erase: false, at: joinedAt)] }

    await harness.repository.finishLeaves(from: nil)
    await harness.repository.finishLeaves(from: "did:key:zAnotherMailbox0000000")
    #expect(sync.calls.isEmpty)

    await harness.repository.finishLeaves(from: Self.ourGroupDID)
    #expect(sync.calls.first == "leaving \(Self.groupID) erase=false -")
  }

  @Test("should not start a second leave of a group that is being left")
  func leavesOnce() async throws {
    let joinedAt = try #require(
      try await harness.members.getSelfMember(groupId: Self.groupID)?.addedAt)
    let sync = RecordingSync()
    harness.repository.setSyncRecorder(sync)
    sync.leaves.withLock { $0 = [QueuedLeave(groupId: Self.groupID, erase: false, at: joinedAt)] }
    let repository = harness.repository
    sync.whileLeaving.withLock { $0 = { await repository.finishLeaves(from: nil) } }

    _ = try groupSuccess(await repository.leaveGroup(groupId: Self.groupID))

    #expect(sync.calls.filter { $0.hasPrefix("leaving") }.count == 1)
  }

  @Test("should refuse to leave a group we already left, and change nothing")
  func refusesToLeaveTwice() async throws {
    // Given
    harness.webSocket.connected = false
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))
    let queued = try await harness.leaveOutbox.getQueued(groupId: Self.groupID)

    // When
    let again = await harness.repository.leaveGroup(groupId: Self.groupID)

    // Then
    _ = try groupFailure(again)
    #expect(try await harness.leaveOutbox.getQueued(groupId: Self.groupID) == queued)
    #expect(harness.advertiser.advertisedLater.count == 1)
  }

  @Test("should refuse to leave a conversation that is not a group")
  func refusesToLeaveADirectChat() async throws {
    // When
    let result = await harness.repository.leaveGroup(groupId: Self.directID)

    // Then
    _ = try groupFailure(result)
    #expect(try await harness.conversations.getConversationById(Self.directID)?.status == "ACTIVE")
    #expect(try await harness.leaveOutbox.getGroupsWithQueuedLeave().isEmpty)
  }

  @Test("should refuse to leave a group we hold no member record of our own for")
  func refusesToLeaveWithoutOurOwnRow() async throws {
    // Given our own row is missing
    try await harness.members.deleteMemberByDid(groupId: Self.groupID, groupDid: Self.ourGroupDID)

    // When
    let result = await harness.repository.leaveGroup(groupId: Self.groupID)

    // Then nothing was written
    _ = try groupFailure(result)
    #expect(try await conversation().status == .active)
    #expect(
      Set(try await harness.members.getOtherMemberDids(groupId: Self.groupID))
        == [Self.bobGroupDID, Self.carolGroupDID])
    #expect(try await harness.leaveOutbox.getGroupsWithQueuedLeave().isEmpty)
  }

  // MARK: - Sending

  @Test("should send group-leave from our group DID to every member and remove each row once sent")
  func sendsTheLeaveToEveryMember() async throws {
    // When
    let result = await harness.repository.leaveGroup(groupId: Self.groupID)

    // Then both frames went out and nothing is left queued
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 2, queued: 0))
    #expect(harness.sentMessages.contains(Self.packedFor(Self.bobGroupDID)))
    #expect(harness.sentMessages.contains(Self.packedFor(Self.carolGroupDID)))
    #expect(try await harness.leaveOutbox.getQueued(groupId: Self.groupID).isEmpty)
    #expect(try await harness.repository.getGroupsWithPendingLeave().isEmpty)

    // And each is a group-leave from the DID we left from, naming only the group
    let packs = harness.navia.packs
    #expect(Set(packs.map(\.to)) == [Self.bobGroupDID, Self.carolGroupDID])
    for pack in packs {
      #expect(pack.from == Self.ourGroupDID)
      let json = try packedJSON(pack.message)
      #expect(json.optString("type") == DIDCommType.groupLeave.rawValue)
      #expect(json.optString("from") == Self.ourGroupDID)
      #expect(json.optJSONObject("body")?.optString("group_id") == Self.groupID)
      #expect(json.optJSONObject("body")?.count == 1)
      #expect(Set(texts(json.optJSONArray("to"))) == [Self.bobGroupDID, Self.carolGroupDID])
    }
  }

  @Test("should send the leave queued while offline on the next live connection")
  func sendsTheQueuedLeaveOnTheNextConnection() async throws {
    // Given we left while offline
    harness.webSocket.connected = false
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))
    #expect(try await harness.repository.getGroupsWithPendingLeave() == [Self.groupID])

    // When the sweep replays it on a live connection
    harness.webSocket.connected = true
    let result = await harness.repository.resendPendingLeave(groupId: Self.groupID)

    // Then
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 2, queued: 0))
    #expect(harness.sentMessages.contains(Self.packedFor(Self.bobGroupDID)))
    #expect(harness.sentMessages.contains(Self.packedFor(Self.carolGroupDID)))
    #expect(try await harness.repository.getGroupsWithPendingLeave().isEmpty)
  }

  @Test("should keep a member queued whose frame could not be packed, and send it on a retry")
  func keepsAnUnpackedMemberQueued() async throws {
    // Given Bob's frame cannot be packed this time
    harness.navia.answerPacks { pack in
      if pack.to == Self.bobGroupDID { throw TestFailure("unknown did") }
      return Self.packedFor(pack.to)
    }

    // When
    let result = await harness.repository.leaveGroup(groupId: Self.groupID)

    // Then Carol got hers and Bob stays queued
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 1, queued: 1))
    #expect(harness.sentMessages.contains(Self.packedFor(Self.carolGroupDID)))
    #expect(
      try await harness.leaveOutbox.getQueued(groupId: Self.groupID).map(\.recipientDid)
        == [Self.bobGroupDID])

    // And a retry that can pack for him sends his and empties the queue
    harness.navia.answerPacks { Self.packedFor($0.to) }
    #expect(
      try groupSuccess(await harness.repository.resendPendingLeave(groupId: Self.groupID))
        == GroupFanOutResult(sent: 1, queued: 0))
    #expect(harness.sentMessages.contains(Self.packedFor(Self.bobGroupDID)))
    #expect(try await harness.leaveOutbox.getQueued(groupId: Self.groupID).isEmpty)
  }

  @Test("should keep everyone queued when the connection drops on the first frame")
  func keepsEveryoneQueuedWhenTheConnectionDrops() async throws {
    // Given the socket refuses the first frame because the connection just went away
    let webSocket = harness.webSocket
    webSocket.stub {
      $0.sendRouted = { _ in
        webSocket.connected = false
        throw TestFailure("socket closed")
      }
    }

    // When
    let result = await harness.repository.leaveGroup(groupId: Self.groupID)

    // Then only one send was tried, and both members stay queued
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 0, queued: 2))
    #expect(harness.sentMessages.count == 1)
    #expect(try await harness.leaveOutbox.getQueued(groupId: Self.groupID).count == 2)
  }

  @Test("should keep a member queued whose frame the socket refused on a live connection")
  func keepsARefusedMemberQueued() async throws {
    // Given the socket refuses Bob's frame only, and stays up
    harness.webSocket.stub {
      $0.sendRouted = { routed in
        let frame = routed.frame
        if frame == Self.packedFor(Self.bobGroupDID) { throw TestFailure("refused") }
      }
    }

    // When
    let result = await harness.repository.leaveGroup(groupId: Self.groupID)

    // Then Carol's went, Bob's waits
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 1, queued: 1))
    #expect(
      try await harness.leaveOutbox.getQueued(groupId: Self.groupID).map(\.recipientDid)
        == [Self.bobGroupDID])
  }

  // MARK: - Afterwards

  @Test("should drop messages, rosters and leaves that still arrive from the group's DIDs")
  func dropsFramesFromTheGroupsDids() async throws {
    // Given
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))
    let messageRepository = FakeMessageRepository()
    let chatHandler = IncomingChatMessageHandler(
      messageRepository: messageRepository, groupRepository: harness.repository,
      incomingNotifier: RecordingIncomingNotifier(), receipts: RecordingDeliveredReceiptQueue(),
      pendingFrames: RecordingPendingGroupFrames())

    // Then no DID of the group finds it any more
    #expect(try await harness.repository.findGroupIdByMemberDid(Self.bobGroupDID) == nil)
    #expect(try await harness.repository.findGroupIdByMemberDid(Self.carolGroupDID) == nil)

    // When Bob still sends a message, a roster naming a newcomer, and a leave of his own
    try await chatHandler.handleMessage(chatMessage(from: Self.bobGroupDID))
    let rosterClaimed = try await harness.handle(
      roster(from: Self.bobGroupDID, [("Erin", Self.erinGroupDID)]))
    let leaveClaimed = try await harness.handle(leave(from: Self.bobGroupDID))

    // Then the message is stored nowhere, and both frames are claimed, so they are ACKed, and
    // write nothing
    #expect(
      !messageRepository.calls.contains {
        if case .saveIncomingMessage = $0 { true } else { false }
      })
    #expect(rosterClaimed)
    #expect(leaveClaimed)
    #expect(
      try await first(harness.members.getMembersIncludingLeft(groupId: Self.groupID))?
        .map(\.groupDid) == [Self.daveGroupDID])
    #expect(try await conversation().status == .closed)
  }

  @Test(
    "should answer an accept of an invite we sent before leaving with the leave, and write no member"
  )
  func answersALateAcceptWithTheLeave() async throws {
    // Given
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))
    harness.clearCalls()

    // When Erin answers the invite we sent her before we left
    let claimed = try await harness.handle(accept(from: Self.erinGroupDID, nonce: "nonce-erin"))

    // Then she gets no way into the group
    #expect(claimed)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.erinGroupDID)
        == nil)
    #expect(try await harness.repository.findGroupIdByMemberDid(Self.erinGroupDID) == nil)
    #expect(try await harness.invites.findInviteByNonce("nonce-erin")?.status == "CANCELLED")

    // And she is told we left, from the group DID the invite gave her, so her side stops sending
    // to it; no roster goes anywhere
    #expect(harness.sentMessages.contains(Self.packedFor(Self.erinGroupDID)))
    let packs = harness.navia.packs
    try #require(packs.count == 1)
    #expect(packs[0].from == Self.ourGroupDID)
    #expect(packs[0].to == Self.erinGroupDID)
    let envelope = try packedJSON(packs[0].message)
    #expect(envelope.optString("type") == DIDCommType.groupLeave.rawValue)
    #expect(envelope.optString("from") == Self.ourGroupDID)
    #expect(try await harness.leaveOutbox.getQueued(groupId: Self.groupID).isEmpty)
  }

  @Test("should keep the leave owed to a late accepter queued while offline")
  func keepsTheLeaveOwedToALateAccepterQueued() async throws {
    // Given we left, and are offline when Erin's accept arrives
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))
    harness.webSocket.connected = false

    // When
    let result = await harness.repository.markInviteAccepted(
      nonce: "nonce-erin", accepterGroupDid: Self.erinGroupDID, accepterName: "Erin",
      accepterPairwiseDid: nil)

    // Then no member is written, and the leave waits for the reconnect sweep
    _ = try groupFailure(result)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.erinGroupDID)
        == nil)
    let queued = try await harness.leaveOutbox.getQueued(groupId: Self.groupID)
    try #require(queued.count == 1)
    #expect(queued[0].recipientDid == Self.erinGroupDID)
    #expect(queued[0].ourGroupDid == Self.ourGroupDID)
    #expect(try await harness.repository.getGroupsWithPendingLeave() == [Self.groupID])
  }

  @Test("should open the conversation again when a new invite to the group we left is accepted")
  func opensTheConversationAgainOnANewInvite() async throws {
    // Given we sent one message that was delivered and one that failed, Bob sent one, and we left
    try await harness.messages.insertMessages([
      message("ours-delivered", sender: Self.ourGroupDID, status: "DELIVERED", timestamp: 6_000),
      message("ours-failed", sender: Self.ourGroupDID, status: "FAILED", timestamp: 6_500),
      message("bobs", sender: Self.bobGroupDID, status: "READ", timestamp: 7_000),
    ])
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))

    // And Bob invites us back over our chat with him
    harness.navia.mint(Self.ourNewGroupDID)
    harness.naviaRepository.stub {
      $0.packRouted = { _, _, _ in
        .success(RoutedFrame(frame: "packed-accept", ackId: "ack-of:packed-accept"))
      }
    }
    _ = try groupSuccess(
      await harness.repository.storeIncomingInvite(
        IncomingGroupInvite(
          groupId: Self.groupID, inviterGroupDid: Self.bobGroupDID,
          inviterPairwiseDid: Self.bobPairwiseDID, inviterName: "Bob", nonce: "nonce-back",
          receivedAt: 9_000, groupName: "Projekat", bundle: testInviterBundle)))
    let stored = try #require(
      try await harness.invites.findIncomingInvite(nonce: "nonce-back", groupId: Self.groupID))

    // When
    let joined = await harness.repository.acceptIncomingInvite(
      inviteId: stored.id, ourDisplayName: "Alice")

    // Then the same conversation is ACTIVE again, under a new group DID of ours
    #expect(try groupSuccess(joined) == Self.groupID)
    #expect(try await conversation().status == .active)
    #expect(try await harness.members.getOurGroupDid(groupId: Self.groupID) == Self.ourNewGroupDID)
    #expect(try await harness.repository.findGroupIdByMemberDid(Self.bobGroupDID) == Self.groupID)

    // And our messages from before the leave are still ours: they are filed under the DID the
    // conversation now knows as ours, and Bob's stays his
    #expect(
      try await conversation().participants.filter(\.isCurrentUser).map(\.userId)
        == [Self.ourNewGroupDID])
    #expect(
      try await harness.messages.getMessageById("ours-delivered")?.senderId == Self.ourNewGroupDID)
    #expect(
      try await harness.messages.getMessageById("ours-failed")?.senderId == Self.ourNewGroupDID)
    #expect(try await harness.messages.getMessageById("bobs")?.senderId == Self.bobGroupDID)

    // And the message that failed before the leave stays FAILED, out of the outbox, while one that
    // fails now is replayed
    try await harness.messages.insertMessage(
      message(
        "ours-failed-now", sender: Self.ourNewGroupDID, status: "FAILED",
        timestamp: GroupHarness.now + 1))
    #expect(try await harness.messages.getFailedMessages().map(\.id) == ["ours-failed-now"])
    #expect(try await harness.messages.getMessageById("ours-failed")?.status == "FAILED")
  }

  // MARK: - Helpers

  /// Our self row, Bob, Carol and Dave's tombstone, the conversation, a roster owed to Bob and an
  /// invite to Erin.
  private func givenGroup() async throws {
    try await harness.members.insertMember(
      member(Self.ourGroupDID, "Alice", isSelf: true, addedAt: 1_000))
    try await harness.members.insertMember(member(Self.bobGroupDID, "Bobo", addedAt: 2_000))
    try await harness.members.insertMember(member(Self.carolGroupDID, "Caty", addedAt: 3_000))
    try await harness.members.insertMember(member(Self.daveGroupDID, "Dave", addedAt: 4_000))
    _ = try await harness.members.markLeft(
      groupId: Self.groupID, groupDid: Self.daveGroupDID, leftAt: 5_000, reason: "LEFT")
    try await harness.conversations.insertConversation(
      conversationRecord(
        Self.groupID, name: "Projekat", type: .group,
        participants: [
          participant(
            Self.ourGroupDID, "Alice", isCurrentUser: true, role: .admin, joinedAt: 1_000),
          participant(Self.bobGroupDID, "Bobo", isCurrentUser: false, joinedAt: 1_000),
          participant(Self.carolGroupDID, "Caty", isCurrentUser: false, joinedAt: 1_000),
        ]))
    try await harness.conversations.insertConversation(
      conversationRecord(
        Self.directID, name: "Bob", type: .direct,
        participants: [
          participant(Self.ourPairwiseDID, "Alice", isCurrentUser: true, joinedAt: 1_000),
          participant(Self.bobPairwiseDID, "Bob", isCurrentUser: false, joinedAt: 1_000),
        ]))
    try await harness.rosterOutbox.enqueue([
      GroupRosterOutboxRecord(
        groupId: Self.groupID, recipientDid: Self.bobGroupDID, queuedAt: 3_000)
    ])
    try await harness.invites.insertGroupInvite(
      GroupInviteRecord(
        id: "invite-erin", groupId: Self.groupID,
        inviteePairwiseDid: "did:key:zErinPairwise00000000",
        inviterGroupDid: Self.ourGroupDID, nonce: "nonce-erin", contactName: "Erin",
        createdAt: 4_000, status: "PENDING"))
  }

  private func conversation() async throws -> Conversation {
    ConversationMapper.toDomainModel(
      try #require(try await harness.conversations.getConversationById(Self.groupID)))
  }

  /// An ACTIVE conversation created at 1 000 and updated at 3 000.
  private func conversationRecord(
    _ id: String, name: String, type: ConversationType, participants: [Participant]
  ) -> ConversationRecord {
    ConversationMapper.toEntity(
      Conversation(
        id: id, name: name, participants: participants, lastMessage: nil, unreadCount: 0,
        isPinned: false, createdAt: 1_000, updatedAt: 3_000, type: type,
        status: .active, avatarUrl: nil))
  }

  private func member(_ did: String, _ name: String, isSelf: Bool = false, addedAt: Int64 = 1_000)
    -> GroupMemberRecord
  {
    GroupMemberRecord(
      groupId: Self.groupID, groupDid: did, displayName: name, isSelf: isSelf, addedAt: addedAt)
  }

  private static func packedFor(_ recipientDid: String) -> String { "packed-for:\(recipientDid)" }

  private func message(_ id: String, sender: String, status: String, timestamp: Int64)
    -> MessageRecord
  {
    MessageRecord(
      id: id, wireId: id, conversationId: Self.groupID, senderId: sender, content: "text of \(id)",
      timestamp: timestamp, status: status, type: "TEXT")
  }

  private func accept(from: String, nonce: String) -> String {
    groupFrame(
      .groupInviteAccept, id: "accept-1", from: from,
      body: jsonObject(["group_id": Self.groupID, "nonce": nonce, "name": "Erin"]))
  }

  private func chatMessage(from: String) -> String {
    var frame = jsonObject([
      "id": "message-uuid-1", "type": Self.chatMessageType, "from": from,
    ])
    frame.put("body", "still here?")
    return frame.serialized() ?? ""
  }

  private func leave(from: String) -> String {
    groupFrame(.groupLeave, id: "leave-1", from: from, body: jsonObject(["group_id": Self.groupID]))
  }

  private func roster(from: String, _ members: [(name: String, did: String)]) -> String {
    var body = jsonObject(["group_id": Self.groupID])
    body.put("members", rosterMembers(members))
    return groupFrame(.groupMembers, id: "roster-1", from: from, body: body)
  }
}
