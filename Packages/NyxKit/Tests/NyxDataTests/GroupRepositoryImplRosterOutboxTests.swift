import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// Pins the group roster outbox in `GroupRepositoryImpl`: an accept owes every other member the
/// updated `group-members` roster, and that obligation has to survive until the frame has actually
/// been handed to the socket. Ported from nyx-android's `GroupRepositoryImplRosterOutboxTest`.
///
/// The accept frame is ACKed to the mediator once its handlers return, so a roster that never left
/// this device is never redelivered, and a member who misses it silently drops every message from
/// the members it does not know. What is asserted here is therefore mostly what is still owed
/// afterwards: who is left in the queue, and whether the counts the caller gets are honest.
///
/// `group_members` and `group_roster_outbox` are the real tables, because the roster path reads
/// back its own writes (an accept inserts a member and then queues everyone the member table
/// names; a replay rebuilds the roster from the member table as it is now). Whether two writes
/// shared one transaction shows in whether both roll back when that transaction fails at its end.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplRosterOutboxTests {
  static let groupID = "group-uuid-1"
  static let ourGroupDID = "did:key:zOurGroupDid000000000"
  static let bobGroupDID = "did:key:zBobGroupDid000000000"
  static let carolGroupDID = "did:key:zCarolGroupDid00000000"
  static let daveGroupDID = "did:key:zDaveGroupDid000000000"
  static let formerMemberDID = "did:key:zFormerMemberDid000000"
  static let nonce = "nonce-roster-1"

  var harness: GroupHarness

  init() throws {
    harness = try GroupHarness()
    // Each recipient gets a distinguishable packed frame, so a send names who it was for
    harness.navia.answerPacks { Self.packedFor($0.to) }
  }

  // MARK: - Queueing on accept

  @Test(
    "should queue the roster for every other member in the same transaction that adds the member")
  func queuesTheRosterWithTheMember() async throws {
    // Given we are in a group with Bob and invited Carol
    try await givenGroupWith(("Bob", Self.bobGroupDID))
    try await givenOutgoingInvite()

    // And the obligation commits with the member row: when the accept's transaction fails as it
    // ends, neither is left, since a process death between two separate commits would leave a
    // member nobody else in the group ever hears about
    harness.transactions.failNextAtEnd()
    _ = try groupFailure(await accept(Self.carolGroupDID, "Carol"))
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.carolGroupDID)
        == nil, "The member row was written outside the accept's transaction")
    #expect(try await queued().isEmpty, "The roster was queued outside the accept's transaction")

    // When Carol's accept is recorded
    let result = await accept(Self.carolGroupDID, "Carol")

    // Then both Bob and Carol are owed the new roster
    _ = try groupSuccess(result)
    #expect(try await queued() == [Self.bobGroupDID, Self.carolGroupDID])
  }

  @Test("should queue nothing when the accepter's group DID belongs to another group")
  func queuesNothingForADidOfAnotherGroup() async throws {
    // Given we are in a group with Bob, invited Carol, and Carol's DID is already a member row of
    // another group on this device
    try await givenGroupWith(("Bob", Self.bobGroupDID))
    try await givenOutgoingInvite()
    var elsewhere = member(Self.carolGroupDID, "Carol", addedAt: 900)
    elsewhere.groupId = "group-uuid-2"
    try await harness.members.insertMember(elsewhere)

    // When an accept arrives from that DID
    let result = await accept(Self.carolGroupDID, "Carol")

    // Then she is not added here and nobody is owed a roster naming her
    _ = try groupFailure(result)
    #expect(
      try await harness.members.getMembersForGroupSnapshot(groupId: Self.groupID).map(\.groupDid)
        == [Self.ourGroupDID, Self.bobGroupDID])
    #expect(try await queued().isEmpty)
  }

  @Test("should only queue the roster while recording an accept")
  func onlyQueuesWhileRecordingAnAccept() async throws {
    // Given
    try await givenGroupWith(("Bob", Self.bobGroupDID))
    try await givenOutgoingInvite()

    // When
    _ = await accept(Self.carolGroupDID, "Carol")

    // Then delivery is left to the broadcast that follows, so nothing is packed or sent here
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  // MARK: - Delivering the queue

  @Test("should send to every queued member and leave nothing queued when connected")
  func sendsToEveryQueuedMember() async throws {
    // Given
    try await givenGroupWith(("Bob", Self.bobGroupDID), ("Carol", Self.carolGroupDID))
    try await givenQueued(Self.bobGroupDID, Self.carolGroupDID)

    // When
    let result = try groupSuccess(
      await harness.repository.broadcastMemberList(groupId: Self.groupID))

    // Then
    #expect(result == GroupFanOutResult(sent: 2, queued: 0))
    #expect(result.isComplete)
    #expect(harness.sentMessages.contains(Self.packedFor(Self.bobGroupDID)))
    #expect(harness.sentMessages.contains(Self.packedFor(Self.carolGroupDID)))
    #expect(try await queued().isEmpty)
  }

  @Test("should tell our linked devices of a roster once, and never of one that went to nobody")
  func tellsOurLinkedDevicesOnce() async throws {
    try await givenGroupWith(("Bob", Self.bobGroupDID), ("Carol", Self.carolGroupDID))
    try await givenQueued(Self.bobGroupDID, Self.carolGroupDID)
    let sync = RecordingSync()
    harness.repository.setSyncRecorder(sync)

    harness.webSocket.connected = false
    _ = await harness.repository.broadcastMemberList(groupId: Self.groupID)
    #expect(sync.calls.isEmpty)

    harness.webSocket.connected = true
    let owed = OSAllocatedUnfairLock(initialState: Set<String>())
    let outbox = harness.rosterOutbox
    sync.whileListing.withLock {
      $0 = {
        let recipients = try? await outbox.getQueuedRecipients(groupId: Self.groupID)
        owed.withLock { $0 = Set(recipients ?? []) }
      }
    }
    _ = await harness.repository.broadcastMemberList(groupId: Self.groupID)
    #expect(
      owed.withLock { $0 } == [Self.bobGroupDID, Self.carolGroupDID],
      "queued before a member is struck off")
    #expect(sync.calls == ["roster \(Self.groupID)", "flush \(Self.groupID)"])
  }

  @Test("should keep every member queued and send nothing while disconnected")
  func keepsEveryoneQueuedWhileDisconnected() async throws {
    // Given
    try await givenGroupWith(("Bob", Self.bobGroupDID), ("Carol", Self.carolGroupDID))
    try await givenQueued(Self.bobGroupDID, Self.carolGroupDID)
    harness.webSocket.connected = false

    // When
    let result = try groupSuccess(
      await harness.repository.broadcastMemberList(groupId: Self.groupID))

    // Then the caller hears "nothing out yet" rather than a success that sent nothing
    #expect(result == GroupFanOutResult(sent: 0, queued: 2))
    #expect(!result.isComplete)
    #expect(harness.sentMessages.isEmpty)
    #expect(try await queued() == [Self.bobGroupDID, Self.carolGroupDID])
  }

  @Test("should replay for a mailbox only the rosters owed from it")
  func replaysForOneMailbox() async throws {
    try await givenGroupWith(("Bob", Self.bobGroupDID))
    try await givenQueued(Self.bobGroupDID)

    _ = try groupSuccess(
      await harness.repository.resendPendingRoster(
        groupId: Self.groupID, from: "did:key:zOtherMailbox0000000"))
    #expect(harness.sentMessages.isEmpty)
    #expect(try await queued() == [Self.bobGroupDID])

    _ = try groupSuccess(
      await harness.repository.resendPendingRoster(groupId: Self.groupID, from: Self.ourGroupDID))
    #expect(try await queued().isEmpty)
  }

  /// Every mailbox is isolated, as at Maximum.
  private struct Isolated: IsolatedMailboxes {
    func isIsolated(_ ourDid: String) async -> Bool { true }
    func isolatedDid(ofConversation conversationId: String) async throws -> String? { nil }
  }

  @Test("the sweep of a connection leaves the rosters of a mailbox to its own link-up")
  mutating func sweepLeavesAMailbox() async throws {
    harness = try GroupHarness(isolated: Isolated())
    try await givenGroupWith(("Bob", Self.bobGroupDID))
    try await givenQueued(Self.bobGroupDID)

    _ = try groupSuccess(await harness.repository.resendPendingRoster(groupId: Self.groupID))
    #expect(harness.sentMessages.isEmpty)
    #expect(try await queued() == [Self.bobGroupDID])

    _ = try groupSuccess(
      await harness.repository.resendPendingRoster(groupId: Self.groupID, from: Self.ourGroupDID))
    #expect(try await queued().isEmpty)
  }

  @Test("should keep a member queued while one of its linked devices has no session")
  func keepsAMemberWhoseDeviceAwaitsASession() async throws {
    // Given Bob has a linked device that no session reaches yet, and Carol has none
    let phone = "did:key:zBobPhoneDid00000000"
    try await givenGroupWith(("Bob", Self.bobGroupDID), ("Carol", Self.carolGroupDID))
    try await givenQueued(Self.bobGroupDID, Self.carolGroupDID)
    try await harness.testDatabase.listDevices(Self.bobGroupDID, [phone])
    harness.navia.setAwaitingSession(from: Self.ourGroupDID, to: phone)

    // When
    let result = await harness.repository.broadcastMemberList(groupId: Self.groupID)

    // Then Bob's copy is owed again, and Carol's is done
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 1, queued: 1))
    #expect(try await queued() == [Self.bobGroupDID])

    // And once the device has its session the row ends
    harness.navia.clearAwaitingSession(from: Self.ourGroupDID, to: phone)
    _ = await harness.repository.broadcastMemberList(groupId: Self.groupID)
    #expect(try await queued().isEmpty)
  }

  @Test("should keep only the member whose pack failed queued")
  func keepsOnlyTheUnpackedMemberQueued() async throws {
    // Given Bob's frame cannot be packed
    try await givenGroupWith(("Bob", Self.bobGroupDID), ("Carol", Self.carolGroupDID))
    try await givenQueued(Self.bobGroupDID, Self.carolGroupDID)
    harness.navia.answerPacks { pack in
      if pack.to == Self.bobGroupDID { throw TestFailure("unknown did") }
      return Self.packedFor(pack.to)
    }

    // When
    let result = await harness.repository.broadcastMemberList(groupId: Self.groupID)

    // Then Carol still gets hers, and Bob waits for the next attempt
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 1, queued: 1))
    #expect(harness.sentMessages.contains(Self.packedFor(Self.carolGroupDID)))
    #expect(try await queued() == [Self.bobGroupDID])
  }

  @Test("should keep the rest queued when the connection drops on a refused frame")
  func keepsTheRestQueuedWhenTheConnectionDrops() async throws {
    // Given the socket goes away while Bob's frame is being handed to it
    try await givenGroupWith(("Bob", Self.bobGroupDID), ("Carol", Self.carolGroupDID))
    try await givenQueued(Self.bobGroupDID, Self.carolGroupDID)
    let webSocket = harness.webSocket
    webSocket.stub {
      $0.sendRouted = { routed in
        let frame = routed.frame
        if frame == Self.packedFor(Self.bobGroupDID) {
          webSocket.connected = false
          throw TestFailure("socket closed")
        }
      }
    }

    // When
    let result = await harness.repository.broadcastMemberList(groupId: Self.groupID)

    // Then nobody is pushed at a dead socket, and nobody is dropped from the queue
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 0, queued: 2))
    #expect(!harness.sentMessages.contains(Self.packedFor(Self.carolGroupDID)))
    #expect(try await queued() == [Self.bobGroupDID, Self.carolGroupDID])
  }

  @Test("should move on to the next member when one frame is refused on a live connection")
  func movesOnWhenOneFrameIsRefused() async throws {
    // Given the socket refuses Bob's frame but the connection holds
    try await givenGroupWith(("Bob", Self.bobGroupDID), ("Carol", Self.carolGroupDID))
    try await givenQueued(Self.bobGroupDID, Self.carolGroupDID)
    harness.webSocket.stub {
      $0.sendRouted = { routed in
        let frame = routed.frame
        if frame == Self.packedFor(Self.bobGroupDID) {
          throw TestFailure("Frame was not enqueued")
        }
      }
    }

    // When
    let result = await harness.repository.broadcastMemberList(groupId: Self.groupID)

    // Then one refused frame does not cost Carol her roster, and Bob stays owed
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 1, queued: 1))
    #expect(harness.sentMessages.contains(Self.packedFor(Self.carolGroupDID)))
    #expect(try await queued() == [Self.bobGroupDID])
  }

  @Test(
    "should keep every member queued and try the next one when the roster frame is refused as too large"
  )
  func keepsEveryoneQueuedWhenTheFrameIsTooLarge() async throws {
    // Given a roster whose frames are over the frame budget: the socket refuses each one and stays
    // connected
    try await givenGroupWith(("Bob", Self.bobGroupDID), ("Carol", Self.carolGroupDID))
    try await givenQueued(Self.bobGroupDID, Self.carolGroupDID)
    harness.webSocket.stub {
      $0.sendRouted = { _ in throw FrameTooLargeError(frameBytes: 786_433, limitBytes: 786_432) }
    }

    // When
    let result = await harness.repository.broadcastMemberList(groupId: Self.groupID)

    // Then every member was tried, nobody left the queue, and the counts say nothing went
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 0, queued: 2))
    #expect(harness.sentMessages.contains(Self.packedFor(Self.bobGroupDID)))
    #expect(harness.sentMessages.contains(Self.packedFor(Self.carolGroupDID)))
    #expect(try await queued() == [Self.bobGroupDID, Self.carolGroupDID])
  }

  @Test("should report a complete broadcast with nothing to send when nobody is queued")
  func reportsACompleteBroadcastWithNothingQueued() async throws {
    // Given a group where every roster has already gone out
    try await givenGroupWith(("Bob", Self.bobGroupDID))

    // When
    let result = await harness.repository.broadcastMemberList(groupId: Self.groupID)

    // Then
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 0, queued: 0))
    #expect(harness.navia.packs.isEmpty)
  }

  @Test("should report a failure when the roster queue cannot be read")
  func reportsAFailureWhenTheQueueCannotBeRead() async throws {
    // Given the database can no longer be read
    try await givenGroupWith(("Bob", Self.bobGroupDID))
    try harness.database.close()

    // When
    let result = await harness.repository.broadcastMemberList(groupId: Self.groupID)

    // Then
    _ = try groupFailure(result)
    #expect(harness.sentMessages.isEmpty)
  }

  // MARK: - Membership changes

  @Test("should drop a queued recipient who is no longer a member")
  func dropsAQueuedFormerMember() async throws {
    // Given a queued row for someone the member table no longer names
    try await givenGroupWith(("Bob", Self.bobGroupDID))
    try await givenQueued(Self.bobGroupDID, Self.formerMemberDID)

    // When
    let result = await harness.repository.resendPendingRoster(groupId: Self.groupID)

    // Then the roster never goes to them, and they stop holding the queue open
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 1, queued: 0))
    #expect(!harness.navia.packs.contains { $0.to == Self.formerMemberDID })
    #expect(try await queued().isEmpty)
  }

  @Test("should clear the queue and send nothing when replaying for a group we are no longer in")
  func clearsTheQueueOfAGroupWeLeft() async throws {
    // Given rows left behind for a group without our own member row
    try await givenQueued(Self.bobGroupDID, Self.carolGroupDID)

    // When
    let result = await harness.repository.resendPendingRoster(groupId: Self.groupID)

    // Then the sweep is told there is nothing left to do, and no member DID stays at rest
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 0, queued: 0))
    #expect(harness.navia.packs.isEmpty)
    #expect(try await queued().isEmpty)
  }

  @Test("should fail and clear the queue when broadcasting for a group we are no longer in")
  func failsAndClearsTheQueueOfAGroupWeLeft() async throws {
    // Given
    try await givenQueued(Self.bobGroupDID)

    // When
    let result = await harness.repository.broadcastMemberList(groupId: Self.groupID)

    // Then
    _ = try groupFailure(result)
    #expect(harness.sentMessages.isEmpty)
    #expect(try await queued().isEmpty)
  }

  // MARK: - What goes on the wire

  @Test("should keep the group-members wire shape")
  func keepsTheWireShape() async throws {
    // Given
    try await givenGroupWith(("Bob", Self.bobGroupDID), ("Carol", Self.carolGroupDID))
    try await givenQueued(Self.bobGroupDID)

    // When
    _ = await harness.repository.broadcastMemberList(groupId: Self.groupID)

    // Then the frame is packed from our group DID to Bob, and carries the whole roster
    let packs = harness.navia.packs.filter {
      $0.from == Self.ourGroupDID && $0.to == Self.bobGroupDID
    }
    try #require(packs.count == 1)
    let envelope = try packedJSON(packs[0].message)
    #expect(!AndroidText.isBlank(envelope.optString("id")))
    #expect(envelope.optString("type") == DIDCommType.groupMembers.rawValue)
    #expect(envelope.optString("from") == Self.ourGroupDID)
    #expect(texts(envelope.optJSONArray("to")) == [Self.bobGroupDID, Self.carolGroupDID])
    let body = try #require(envelope.optJSONObject("body"))
    #expect(body.optString("group_id") == Self.groupID)
    #expect(
      Self.rosterEntries(body)
        == [
          ["Alice", Self.ourGroupDID], ["Bob", Self.bobGroupDID], ["Carol", Self.carolGroupDID],
        ])
  }

  @Test("should replay the current roster rather than the one at queue time")
  func replaysTheCurrentRoster() async throws {
    // Given Bob was queued while the group was only us and him, and Carol joined since
    try await givenGroupWith(("Bob", Self.bobGroupDID))
    try await givenQueued(Self.bobGroupDID)
    try await harness.members.insertMember(member(Self.carolGroupDID, "Carol", addedAt: 3_000))

    // When the queue is replayed
    _ = await harness.repository.resendPendingRoster(groupId: Self.groupID)

    // Then Bob hears about Carol too
    let packs = harness.navia.packs.filter { $0.to == Self.bobGroupDID }
    try #require(packs.count == 1)
    let body = try #require(try packedJSON(packs[0].message).optJSONObject("body"))
    #expect(Self.rosterEntries(body).map { $0[0] } == ["Alice", "Bob", "Carol"])
  }

  @Test("should give every roster delivery a fresh id")
  func givesEveryDeliveryAFreshId() async throws {
    // Given Bob gets one roster, then a second accept owes him another
    try await givenGroupWith(("Bob", Self.bobGroupDID))
    try await givenOutgoingInvite()
    try await givenQueued(Self.bobGroupDID)
    _ = await harness.repository.broadcastMemberList(groupId: Self.groupID)
    _ = await accept(Self.carolGroupDID, "Carol")

    // When
    _ = await harness.repository.broadcastMemberList(groupId: Self.groupID)

    // Then the second roster does not reuse the first one's id: receivers dedupe on `id`, so the
    // newer roster would be dropped as a duplicate
    let ids = try harness.navia.packs.filter { $0.to == Self.bobGroupDID }
      .map { try packedJSON($0.message).optString("id") }
    try #require(ids.count == 2)
    #expect(ids[0] != ids[1])
  }

  // MARK: - Concurrency and cancellation

  @Test("should not lose a newer roster when an accept lands during a replay")
  func keepsANewerRosterOwedDuringAReplay() async throws {
    // Given a replay to Bob that is parked while packing the roster of {us, Bob}
    try await givenGroupWith(("Bob", Self.bobGroupDID))
    try await givenOutgoingInvite()
    try await givenQueued(Self.bobGroupDID)
    let packing = TestGate()
    let packGate = TestGate()
    harness.navia.answerPacks { pack in
      packing.open()
      try await packGate.wait()
      return Self.packedFor(pack.to)
    }
    let repository = harness.repository
    let replay = Task { await repository.resendPendingRoster(groupId: Self.groupID) }
    try await packing.wait()

    // When Dave's accept is recorded while that replay is still in flight
    let accept = Task {
      await repository.markInviteAccepted(
        nonce: Self.nonce, accepterGroupDid: Self.daveGroupDID, accepterName: "Dave")
    }
    for _ in 0..<100 { await Task.yield() }
    packGate.open()
    _ = await replay.value
    _ = await accept.value

    // Then the replay's remove did not take out the obligation the accept wrote after it: Bob is
    // still owed the roster that names Dave
    #expect(try await queued() == [Self.bobGroupDID, Self.daveGroupDID])

    // And the next delivery sends it
    _ = await harness.repository.broadcastMemberList(groupId: Self.groupID)
    let packs = harness.navia.packs.filter { $0.to == Self.bobGroupDID }
    try #require(packs.count == 2)
    let body = try #require(try packedJSON(packs[1].message).optJSONObject("body"))
    let names = Self.rosterEntries(body).map { $0[0] }
    #expect(names.contains("Dave"), "Bob's latest roster names Dave: \(names)")
  }

  @Test(
    "should rethrow cancellation raised while packing the roster and keep the member queued")
  func reportsCancellationRaisedWhilePacking() async throws {
    // Given the sweep is cancelled while Bob's frame is being packed
    try await givenGroupWith(("Bob", Self.bobGroupDID))
    try await givenQueued(Self.bobGroupDID)
    harness.navia.answerPacks { _ in throw CancellationError() }

    // When
    let result = await harness.repository.resendPendingRoster(groupId: Self.groupID)

    // Then the cancellation reaches the sweep instead of reading as a pack failure
    #expect(isCancelled(result))
    #expect(try await queued() == [Self.bobGroupDID])
  }

  // MARK: - Fixtures

  private static func packedFor(_ recipientDid: String) -> String { "packed:\(recipientDid)" }

  private func member(_ groupDid: String, _ name: String, addedAt: Int64, isSelf: Bool = false)
    -> GroupMemberRecord
  {
    GroupMemberRecord(
      groupId: Self.groupID, groupDid: groupDid, displayName: name, isSelf: isSelf,
      addedAt: addedAt, addedByDid: isSelf ? nil : Self.ourGroupDID)
  }

  /// Us ("Alice") plus `others`, added in the order given.
  private func givenGroupWith(_ others: (name: String, did: String)...) async throws {
    try await harness.members.insertMember(
      member(Self.ourGroupDID, "Alice", addedAt: 1_000, isSelf: true))
    for (index, other) in others.enumerated() {
      try await harness.members.insertMember(
        member(other.did, other.name, addedAt: 2_000 + Int64(index)))
    }
  }

  private func givenQueued(_ recipientDids: String...) async throws {
    try await harness.rosterOutbox.enqueue(
      recipientDids.map {
        GroupRosterOutboxRecord(groupId: Self.groupID, recipientDid: $0, queuedAt: 5_000)
      })
  }

  private func givenOutgoingInvite() async throws {
    try await harness.invites.insertGroupInvite(
      GroupInviteRecord(
        id: "invite-row-1", groupId: Self.groupID,
        inviteePairwiseDid: "did:key:zInviteePairwise00000", inviterGroupDid: Self.ourGroupDID,
        nonce: Self.nonce, contactName: "Invitee", createdAt: 1_000, status: "PENDING"))
  }

  private func accept(_ accepterGroupDid: String, _ name: String) async
    -> AppResult<GroupInviteAcceptOutcome>
  {
    await harness.repository.markInviteAccepted(
      nonce: Self.nonce, accepterGroupDid: accepterGroupDid, accepterName: name)
  }

  /// Who the group's roster is still owed to.
  private func queued() async throws -> Set<String> {
    Set(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID))
  }

  /// A roster body's `members` as `[name, did]`, in order.
  private static func rosterEntries(_ body: JSONObject) -> [[String]] {
    (body.optJSONArray("members") ?? JSONArray()).compactMap { $0?.objectValue }
      .map { [$0.optString("name"), $0.optString("did")] }
  }
}
