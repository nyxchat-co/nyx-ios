import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// Removing a member (`docs/protocols/groups.md`, "Leaving and removal"), from both sides, over the
/// real `IncomingGroupMessageHandler` and `GroupRepositoryImpl` on a real database. Ported from
/// nyx-android's `GroupRepositoryImplRemoveTest`.
///
/// Only the group's creator may remove a member, and the creator is the group DID our own member
/// row records: from the `admin_did` of the invite we accepted, or from the `"admin": true` entry of
/// a roster from the member we joined through, and never replaced. A member who learns it that way
/// passes our roster on to the members who joined through them. A `group-remove` is applied only
/// from that DID, authenticated, not a member who left, for that group, and never naming the
/// creator. Applied, it writes what a leave writes, with reason `REMOVED`, and a DID we do not know
/// yet gets the same tombstone; one naming us closes the group as our own leave would, records that
/// we were removed, and sends a leave only to the members who joined through us.
///
/// The creator's side queues the removal for every current member, the removed one included, in
/// the transaction that turns the member's row into a tombstone, and for every member a roster
/// adds later, and the frames go out from that queue, now or on the reconnect sweep.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplRemoveTests {
  static let groupID = "group-uuid-1"
  static let otherGroupID = "group-uuid-2"
  static let directID = "direct-bob"
  static let ourGroupDID = "did:key:zOurGroupDid000000000"
  static let ourOtherGroupDID = "did:key:zOurGroupDid111111111"
  static let ourPairwiseDID = "did:key:zOurPairwise000000000"
  static let bobPairwiseDID = "did:key:zBobPairwise000000000"
  static let bobGroupDID = "did:key:zBobGroupDid000000000"
  static let carolGroupDID = "did:key:zCarolGroupDid00000000"
  static let daveGroupDID = "did:key:zDaveGroupDid000000000"
  static let malloryGroupDID = "did:key:zMalloryGroupDid00000"
  static let erinGroupDID = "did:key:zErinGroupDid000000000"
  static let frankGroupDID = "did:key:zFrankGroupDid00000000"

  let harness: GroupHarness

  init() throws {
    harness = try GroupHarness()
  }

  private init(harness: GroupHarness) {
    self.harness = harness
  }

  // MARK: - A member who was away

  @Test("sends what a returning member missed when its time comes, nothing to one removed since")
  func catchesUpAReturningMember() async throws {
    // Given we created the group, Dave left it, and Bob, back after a long absence, is owed that
    try await givenGroup(creator: Self.ourGroupDID)
    _ = await harness.repository.recordMemberLeft(
      groupId: Self.groupID, memberGroupDid: Self.daveGroupDID)
    try await harness.rosterOutbox.clearGroup(groupId: Self.groupID)
    try await harness.rosterOutbox.enqueueIfAbsent(
      GroupRosterOutboxRecord(
        groupId: Self.groupID, recipientDid: Self.bobGroupDID, queuedAt: GroupHarness.now + 60_000))
    func leave(to recipient: String, at: Int64) -> GroupRemoveOutboxRecord {
      GroupRemoveOutboxRecord(
        groupId: Self.groupID, removedDid: Self.daveGroupDID, recipientDid: recipient,
        ourGroupDid: Self.ourGroupDID, queuedAt: at)
    }
    try await harness.removeOutbox.enqueue([
      leave(to: Self.bobGroupDID, at: GroupHarness.now + 60_000)
    ])

    // When a sweep comes before that time
    try await harness.sweep()
    #expect(harness.navia.packs.isEmpty)

    // And one after it, with Carol, who was owed it too, removed since
    try await harness.members.markLeft(
      groupId: Self.groupID, groupDid: Self.carolGroupDID, leftAt: 5_000, reason: "REMOVED")
    try await harness.rosterOutbox.clearGroup(groupId: Self.groupID)
    try await harness.removeOutbox.remove(
      groupId: Self.groupID, removedDid: Self.daveGroupDID, recipientDid: Self.bobGroupDID)
    try await harness.removeOutbox.enqueue([
      leave(to: Self.bobGroupDID, at: 1_000), leave(to: Self.carolGroupDID, at: 1_000),
    ])
    try await harness.sweep()

    // Then only Bob hears of it, as a leave, and nothing stays queued for Carol
    let pack = try #require(harness.navia.packs.first)
    #expect(harness.navia.packs.count == 1)
    #expect(pack.to == Self.bobGroupDID)
    let body = try #require(try packedJSON(pack.message).optJSONObject("body"))
    #expect(body.optString("did") == Self.daveGroupDID)
    #expect(body.optBoolean("left"))
    #expect(try await harness.removeOutbox.getAllQueued().isEmpty)
  }

  @Test(
    "records a leave the creator passes on as a leave, and a removal when we were never away",
    arguments: [(true, "LEFT"), (false, "REMOVED")])
  func recordsALeavePassedOn(justBack: Bool, reason: String) async throws {
    harness.absence.justBack = justBack
    try await givenGroup(creator: Self.bobGroupDID)
    var body = jsonObject(["group_id": Self.groupID, "did": Self.carolGroupDID])
    body.put("left", true)

    try await harness.handle(
      groupFrame(.groupRemove, id: "remove-1", from: Self.bobGroupDID, body: body))

    #expect(try await leftReason(Self.carolGroupDID) == reason)
  }

  // MARK: - Receiving: accepted only from the creator

  @Test(
    "should turn the removed member's row into a REMOVED tombstone, rewrite the participants and drop their queued roster"
  )
  func turnsTheRemovedRowIntoATombstone() async throws {
    // Given Bob created the group we are in
    try await givenGroup(creator: Self.bobGroupDID)

    // When Bob removes Carol
    let handled = try await harness.handle(
      remove(from: Self.bobGroupDID, did: Self.carolGroupDID))

    // Then her row stays as a tombstone of a removal
    #expect(handled)
    let carol = try #require(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.carolGroupDID))
    #expect(carol.leftAt == GroupHarness.now)
    #expect(carol.leftReason == "REMOVED")

    // And the conversation and the roster queue no longer name her, and routing skips her
    #expect(
      try await participants().map(\.userId)
        == [Self.ourGroupDID, Self.bobGroupDID, Self.daveGroupDID])
    #expect(
      try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID)
        == [Self.daveGroupDID])
    #expect(try await otherMemberDids() == [Self.bobGroupDID, Self.daveGroupDID])
    #expect(try await harness.repository.findGroupIdByMemberDid(Self.carolGroupDID) == nil)

    // And her name still signs her old messages
    let senders = try #require(
      try await first(harness.repository.getGroupSenders(groupId: Self.groupID)))
    #expect(
      senders.filter { $0.groupDid == Self.carolGroupDID }
        == [GroupMember(name: "Caty", groupDid: Self.carolGroupDID)])

    // And nothing was sent back
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("should change nothing on a second removal of the same member")
  func changesNothingOnASecondRemoval() async throws {
    // Given Bob removed Carol
    try await givenGroup(creator: Self.bobGroupDID)
    try await harness.handle(remove(from: Self.bobGroupDID, did: Self.carolGroupDID))
    let tombstone = try await harness.members.getMember(
      groupId: Self.groupID, groupDid: Self.carolGroupDID)

    // When the removal arrives again
    let outcome = try await recordRemoved(Self.bobGroupDID, Self.carolGroupDID)

    // Then
    #expect(outcome == .alreadyGone)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.carolGroupDID)
        == tombstone)
  }

  @Test("should drop a removal from a stranger")
  func dropsARemovalFromAStranger() async throws {
    try await givenGroup(creator: Self.bobGroupDID)
    let handled = try await harness.handle(
      remove(from: Self.malloryGroupDID, did: Self.carolGroupDID))
    #expect(handled)
    #expect(try await recordRemoved(Self.malloryGroupDID, Self.carolGroupDID) == .notCreator)
    try await expectNothingChanged()
  }

  @Test(
    "should remove nobody on the word of a member who is not the creator, and keep it in case they take over"
  )
  func keepsARemovalFromANonCreator() async throws {
    try await givenGroup(creator: Self.bobGroupDID)
    let handled = try await harness.handle(
      remove(from: Self.daveGroupDID, did: Self.carolGroupDID))
    #expect(handled)
    #expect(try await recordRemoved(Self.daveGroupDID, Self.carolGroupDID) == .pendingCreator)
    try await expectNothingChanged()
    #expect(try await kept() == [[Self.daveGroupDID, Self.carolGroupDID]])
  }

  @Test("should drop a removal in which the creator names themselves")
  func dropsARemovalNamingTheCreator() async throws {
    try await givenGroup(creator: Self.bobGroupDID)
    let handled = try await harness.handle(remove(from: Self.bobGroupDID, did: Self.bobGroupDID))
    #expect(handled)
    #expect(try await recordRemoved(Self.bobGroupDID, Self.bobGroupDID) == .namesCreator)
    try await expectNothingChanged()
  }

  @Test("should drop a removal for another group, where the sender is not the creator")
  func dropsARemovalForAnotherGroup() async throws {
    // Given Bob created this group, and Dave created another group Bob is also in
    try await givenGroup(creator: Self.bobGroupDID)
    try await harness.members.insertMember(
      member(
        Self.ourOtherGroupDID, "Alice", groupId: Self.otherGroupID, isSelf: true,
        adminDid: Self.daveGroupDID))
    try await harness.members.insertMember(
      member(Self.daveGroupDID, "Dave", groupId: Self.otherGroupID))
    try await harness.members.insertMember(
      member(Self.bobGroupDID, "Bobo", groupId: Self.otherGroupID))
    try await harness.members.insertMember(
      member(Self.malloryGroupDID, "Mal", groupId: Self.otherGroupID))

    // When Bob sends a removal naming the other group
    let handled = try await harness.handle(
      remove(from: Self.bobGroupDID, did: Self.malloryGroupDID, groupId: Self.otherGroupID))

    // Then it is claimed and Mallory stays
    #expect(handled)
    #expect(
      try await harness.members.getMember(
        groupId: Self.otherGroupID, groupDid: Self.malloryGroupDID)?
        .leftAt == nil)
    try await expectNothingChanged()
  }

  @Test("should drop a removal for a group we hold no member record of our own for")
  func dropsARemovalForAGroupWeAreNotIn() async throws {
    try await givenGroup(creator: Self.bobGroupDID)
    let handled = try await harness.handle(
      remove(from: Self.bobGroupDID, did: Self.carolGroupDID, groupId: Self.otherGroupID))
    #expect(handled)
    #expect(
      try await recordRemoved(Self.bobGroupDID, Self.carolGroupDID, groupId: Self.otherGroupID)
        == .notOurGroup)
    try await expectNothingChanged()
  }

  @Test("should keep a removal, and apply nothing, while we do not know who created the group")
  func keepsARemovalWhileTheCreatorIsUnknown() async throws {
    // Given a group joined before the creator was recorded, from a client that names none
    try await givenGroup(creator: nil)
    let handled = try await harness.handle(
      remove(from: Self.bobGroupDID, did: Self.carolGroupDID))
    #expect(handled)
    #expect(try await recordRemoved(Self.bobGroupDID, Self.carolGroupDID) == .pendingCreator)
    try await expectNothingChanged()

    // One row however often the frame arrives
    #expect(try await kept() == [[Self.bobGroupDID, Self.carolGroupDID]])
  }

  // MARK: - The Olm session of a member who is gone

  @Test("should drop the session with a member the creator removed, and only that one")
  func dropsTheSessionOfARemovedMember() async throws {
    // Given Bob created the group
    try await givenGroup(creator: Self.bobGroupDID)

    // When Bob removes Carol
    #expect(try await harness.handle(remove(from: Self.bobGroupDID, did: Self.carolGroupDID)))

    // Then her session goes and nobody else's
    #expect(peersRemoved() == [[Self.carolGroupDID]])
  }

  @Test("should leave every session alone when a removal is refused")
  func keepsTheSessionsOfARefusedRemoval() async throws {
    try await givenGroup(creator: Self.bobGroupDID)

    // Not from the creator: an ordinary member, and a stranger
    _ = try await recordRemoved(Self.daveGroupDID, Self.carolGroupDID)
    _ = try await recordRemoved(Self.malloryGroupDID, Self.carolGroupDID)
    // Naming the creator
    _ = try await recordRemoved(Self.bobGroupDID, Self.bobGroupDID)

    #expect(peersRemoved().isEmpty)
  }

  @Test(
    "should keep the sessions while a removal waits for a known creator, then drop it on the roster"
  )
  func dropsTheSessionWhenTheRosterSettlesARemoval() async throws {
    // Given we do not know who created the group, and a removal is kept
    try await givenGroup(creator: nil)
    #expect(try await recordRemoved(Self.bobGroupDID, Self.carolGroupDID) == .pendingCreator)
    #expect(peersRemoved().isEmpty)

    // When the roster names Bob as the creator
    var body = jsonObject(["group_id": Self.groupID])
    body.put(
      "members",
      rosterMembers(
        [
          (name: "Bobo", did: Self.bobGroupDID), (name: "Caty", did: Self.carolGroupDID),
          (name: "Alice", did: Self.ourGroupDID), (name: "Dave", did: Self.daveGroupDID),
        ], admin: Self.bobGroupDID))
    #expect(
      try await harness.handle(
        groupFrame(
          .groupMembers, id: "roster-settle", from: Self.bobGroupDID, to: [Self.ourGroupDID],
          body: body)))

    // Then Carol's session goes
    #expect(peersRemoved() == [[Self.carolGroupDID]])
  }

  @Test("should drop the session of a member who left, and not of one who is unknown")
  func dropsTheSessionOfAMemberWhoLeft() async throws {
    try await givenGroup(creator: Self.bobGroupDID)

    _ = try groupSuccess(
      await harness.repository.recordMemberLeft(
        groupId: Self.groupID, memberGroupDid: Self.malloryGroupDID))
    #expect(peersRemoved().isEmpty)

    _ = try groupSuccess(
      await harness.repository.recordMemberLeft(
        groupId: Self.groupID, memberGroupDid: Self.carolGroupDID))
    #expect(peersRemoved() == [[Self.carolGroupDID]])
  }

  @Test("should drop a removal from a creator who left the group")
  func dropsARemovalFromACreatorWhoLeft() async throws {
    // Given Bob created the group, then left it
    try await givenGroup(creator: Self.bobGroupDID)
    _ = try groupSuccess(
      await harness.repository.recordMemberLeft(
        groupId: Self.groupID, memberGroupDid: Self.bobGroupDID))

    // When a removal from him still arrives
    let outcome = try await recordRemoved(Self.bobGroupDID, Self.carolGroupDID)

    // Then Carol stays
    #expect(outcome == .notCreator)
    #expect(try await leftAt(Self.carolGroupDID) == nil)
  }

  @Test("should drop a removal from one of our own group DIDs")
  func dropsARemovalFromOurOwnDid() async throws {
    // Given we created the group
    try await givenGroup(creator: Self.ourGroupDID)

    // When a frame claims to come from our own DID
    let outcome = try await recordRemoved(Self.ourGroupDID, Self.carolGroupDID)

    // Then
    #expect(outcome == .ourOwnDid)
    #expect(try await leftAt(Self.carolGroupDID) == nil)
  }

  @Test(
    "should keep a member we did not know yet out of the group once the creator removed them, whatever roster lists them later"
  )
  func keepsAnUnknownRemovedMemberOut() async throws {
    // Given Bob created the group, and Dave invited Erin, whom his roster has not told us about yet
    try await givenGroup(creator: Self.bobGroupDID)

    // When Bob's removal of Erin arrives first
    let handled = try await harness.handle(remove(from: Self.bobGroupDID, did: Self.erinGroupDID))

    // Then she is recorded as removed, and the group is as it was
    #expect(handled)
    #expect(try await recordRemoved(Self.bobGroupDID, Self.erinGroupDID) == .alreadyGone)
    let tombstone = try await harness.members.getMember(
      groupId: Self.groupID, groupDid: Self.erinGroupDID)
    #expect(tombstone?.leftReason == "REMOVED")
    #expect(tombstone?.leftAt != nil)
    try await expectNothingChanged()

    // And when Dave's roster, sent before he saw the removal, still lists her
    try await harness.handle(
      roster(
        from: Self.daveGroupDID, ("Alice", Self.ourGroupDID), ("Bobo", Self.bobGroupDID),
        ("Caty", Self.carolGroupDID), ("Dave", Self.daveGroupDID), ("Erin", Self.erinGroupDID)))

    // Then she stays out, and nothing routes to her
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.erinGroupDID)
        == tombstone)
    #expect(!(try await participants().map(\.userId).contains(Self.erinGroupDID)))
    #expect(!(try await otherMemberDids().contains(Self.erinGroupDID)))
    #expect(try await harness.repository.findGroupIdByMemberDid(Self.erinGroupDID) == nil)
  }

  @Test("should drop a removal naming a DID this device holds elsewhere")
  func dropsARemovalNamingADidHeldElsewhere() async throws {
    // Given Bob created this group, Mallory is a member of another group, and we are in that one
    // too
    try await givenGroup(creator: Self.bobGroupDID)
    try await harness.members.insertMember(
      member(Self.ourOtherGroupDID, "Alice", groupId: Self.otherGroupID, isSelf: true))
    try await harness.members.insertMember(
      member(Self.malloryGroupDID, "Mal", groupId: Self.otherGroupID))

    // When Bob names either DID
    let mallory = try await recordRemoved(Self.bobGroupDID, Self.malloryGroupDID)
    let ours = try await recordRemoved(Self.bobGroupDID, Self.ourOtherGroupDID)

    // Then neither gets a row in this group, and the other group is untouched
    #expect(mallory == .didInUse)
    #expect(ours == .didInUse)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.malloryGroupDID)
        == nil)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.ourOtherGroupDID)
        == nil)
    #expect(
      try await harness.members.getMember(
        groupId: Self.otherGroupID, groupDid: Self.malloryGroupDID)?
        .leftAt == nil)
    try await expectNothingChanged()
  }

  @Test(
    "should take a removal from the creator our row names before the roster that lists them arrives"
  )
  func takesARemovalFromACreatorNoRosterListedYet() async throws {
    // Given we joined through Bob, whose invite named Erin as the creator, and the roster naming
    // her has not arrived
    try await givenGroup(creator: Self.erinGroupDID)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.erinGroupDID)
        == nil)

    // When her removal of Carol arrives
    let handled = try await harness.handle(
      remove(from: Self.erinGroupDID, did: Self.carolGroupDID))

    // Then Carol is removed
    #expect(handled)
    #expect(try await leftReason(Self.carolGroupDID) == "REMOVED")

    // And Bob's roster, which still lists Carol, adds Erin and not Carol
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Alice", Self.ourGroupDID), ("Bobo", Self.bobGroupDID),
        ("Caty", Self.carolGroupDID), ("Dave", Self.daveGroupDID), ("Erin", Self.erinGroupDID)))
    #expect(
      try await otherMemberDids() == [Self.bobGroupDID, Self.daveGroupDID, Self.erinGroupDID])
    #expect(try await leftReason(Self.carolGroupDID) == "REMOVED")
  }

  @Test("should not bring back a removed member through a stale roster")
  func doesNotBringBackARemovedMember() async throws {
    // Given Bob removed Carol
    try await givenGroup(creator: Self.bobGroupDID)
    try await harness.handle(remove(from: Self.bobGroupDID, did: Self.carolGroupDID))
    let tombstone = try await harness.members.getMember(
      groupId: Self.groupID, groupDid: Self.carolGroupDID)

    // When Dave, who has not heard of it yet, sends a roster that still lists her
    let handled = try await harness.handle(
      roster(
        from: Self.daveGroupDID, ("Alice", Self.ourGroupDID), ("Bobo", Self.bobGroupDID),
        ("Caty", Self.carolGroupDID), ("Dave", Self.daveGroupDID)))

    // Then she stays removed, and nothing routes to her
    #expect(handled)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.carolGroupDID)
        == tombstone)
    #expect(!(try await participants().map(\.userId).contains(Self.carolGroupDID)))
    #expect(!(try await otherMemberDids().contains(Self.carolGroupDID)))
  }

  // MARK: - Receiving: a removal that names us

  @Test(
    "should close the group like a leave when the creator removes us, and send nothing back when nobody joined through us"
  )
  func closesTheGroupWhenTheCreatorRemovesUs() async throws {
    // Given Bob created the group, and a message of ours is in it
    try await givenGroup(creator: Self.bobGroupDID)
    try await harness.messages.insertMessage(message("m-1", sender: Self.ourGroupDID))

    // When Bob removes us
    let handled = try await harness.handle(remove(from: Self.bobGroupDID, did: Self.ourGroupDID))

    // Then the conversation is CLOSED, with its history and its participants kept
    #expect(handled)
    let conversation = try await conversation()
    #expect(conversation.status == .closed)
    #expect(
      conversation.participants.first { $0.userId == Self.ourGroupDID }?.isCurrentUser == true)
    #expect(try await harness.messages.getMessageById("m-1") != nil)

    // And every current member row is gone, ours included, so nothing routes to the group
    #expect(try await harness.members.getSelfMember(groupId: Self.groupID) == nil)
    #expect(try await harness.members.getMembersForGroupSnapshot(groupId: Self.groupID).isEmpty)
    #expect(try await harness.repository.findGroupIdByMemberDid(Self.bobGroupDID) == nil)
    #expect(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID).isEmpty)

    // And the group reads as one we were removed from, not one we left
    #expect(try await removedFrom() == [Self.groupID])

    // And no leave is owed and nothing went out; the mediator is told the DID receives nothing
    #expect(try await harness.leaveOutbox.getQueued(groupId: Self.groupID).isEmpty)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.advertiser.advertisedLater == [Self.ourGroupDID])
  }

  @Test(
    "should tell the members who joined through us that we left when the creator removes us, and nobody else"
  )
  func tellsTheMembersWhoJoinedThroughUs() async throws {
    // Given Bob created the group, and Erin joined through our invite; Bob may not know her yet
    try await givenGroup(creator: Self.bobGroupDID)
    try await harness.members.insertMember(
      member(Self.erinGroupDID, "Erin", addedAt: 5_000, addedByDid: Self.ourGroupDID))
    harness.webSocket.connected = false

    // When Bob removes us while we are offline
    try await harness.handle(remove(from: Self.bobGroupDID, did: Self.ourGroupDID))

    // Then the group is closed, and a leave from our group DID is owed to Erin alone
    #expect(try await harness.conversations.getConversationById(Self.groupID)?.status == "CLOSED")
    let owed = try await harness.leaveOutbox.getQueued(groupId: Self.groupID)
    #expect(owed.map(\.recipientDid) == [Self.erinGroupDID])
    #expect(owed.map(\.ourGroupDid) == [Self.ourGroupDID])

    // And the keys of our group DID stay while she is owed it
    #expect(
      try groupSuccess(await harness.repository.deleteKeysOfEndedMemberships(endedBefore: .max))
        == 0)
    #expect(harness.navia.removals.isEmpty)

    // And once we are back online, it reaches her, from our group DID
    harness.webSocket.connected = true
    #expect(
      try groupSuccess(await harness.repository.resendPendingLeave(groupId: Self.groupID))
        == GroupFanOutResult(sent: 1, queued: 0))
    let packs = harness.navia.packs
    try #require(packs.count == 1)
    #expect(try packedJSON(packs[0].message).optString("type") == DIDCommType.groupLeave.rawValue)
    #expect(packs[0].from == Self.ourGroupDID)
    #expect(packs[0].to == Self.erinGroupDID)
  }

  @Test(
    "should send the leave owed to the members who joined through us right after the removal when online"
  )
  func sendsTheOwedLeaveRightAfterTheRemoval() async throws {
    // Given Bob created the group, and Erin joined through our invite
    try await givenGroup(creator: Self.bobGroupDID)
    try await harness.members.insertMember(
      member(Self.erinGroupDID, "Erin", addedAt: 5_000, addedByDid: Self.ourGroupDID))

    // When Bob removes us
    try await harness.handle(remove(from: Self.bobGroupDID, did: Self.ourGroupDID))

    // Then the leave went to Erin at once, after the closing advertise, and nothing is left queued
    #expect(harness.advertiser.advertisedLater == [Self.ourGroupDID])
    #expect(harness.navia.packs.map(\.to) == [Self.erinGroupDID])
    #expect(harness.sentMessages.contains(Self.packedFor(Self.erinGroupDID)))
    #expect(try await harness.repository.getGroupsWithPendingLeave().isEmpty)
  }

  @Test(
    "tells every member but the remover we are gone when the removal arrives as it is sent, and only those we invited when it was late"
  )
  func tellsEveryoneOfALiveRemoval() async throws {
    let everyone = [Self.carolGroupDID, Self.daveGroupDID, Self.erinGroupDID]
    let cases: [(after: Int64?, told: [String])] = [
      (0, everyone), (5_000, everyone), (-60_000, [Self.erinGroupDID]),
      (60_000, [Self.erinGroupDID]), (nil, [Self.erinGroupDID]),
    ]
    for (after, told) in cases {
      let suite = try Self()
      let harness = suite.harness
      try await suite.givenGroup(creator: Self.bobGroupDID)
      try await harness.members.insertMember(
        suite.member(Self.erinGroupDID, "Erin", addedAt: 5_000, addedByDid: Self.ourGroupDID))
      // Nothing goes out, so the queue shows what is owed
      harness.webSocket.connected = false

      _ = try groupSuccess(
        await harness.repository.recordMemberRemoved(
          groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
          removedGroupDid: Self.ourGroupDID, receivedAt: nil, left: false,
          deliveredAt: after.map { GroupHarness.now + $0 }))

      let owed = try await harness.leaveOutbox.getQueued(groupId: Self.groupID)
      #expect(owed.map(\.recipientDid).sorted() == told.sorted(), "\(String(describing: after))")
    }
  }

  @Test("answers a removal that arrives as it is sent after a random wait, and wakes for it")
  func answersALiveRemovalLater() async throws {
    let suite = try Self(harness: GroupHarness(draw: { 0.999_999 }))
    let harness = suite.harness
    try await suite.givenGroup(creator: Self.bobGroupDID)

    _ = try groupSuccess(
      await harness.repository.recordMemberRemoved(
        groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
        removedGroupDid: Self.ourGroupDID, receivedAt: nil, left: false,
        deliveredAt: GroupHarness.now))

    let free = GroupHarness.now + AppConstants.Group.removedAnswerMaxDelay.wholeMilliseconds
    #expect(try await harness.leaveOutbox.getHeldUntil(now: GroupHarness.now) == [free])
    #expect(harness.absence.wakes == [free])
    #expect(harness.navia.packs.isEmpty)

    harness.clock.advance(by: AppConstants.Group.removedAnswerMaxDelay)
    #expect(
      try groupSuccess(await harness.repository.resendPendingLeave(groupId: Self.groupID))
        == GroupFanOutResult(sent: 2, queued: 0))
  }

  @Test("tells the member it removes last, after the others")
  func tellsTheRemovedMemberLast() async throws {
    try await givenGroup(creator: Self.ourGroupDID)

    _ = try groupSuccess(
      await harness.repository.removeMember(
        groupId: Self.groupID, memberGroupDid: Self.bobGroupDID))

    let removals = try harness.navia.packs.filter {
      try packedJSON($0.message).optString("type") == DIDCommType.groupRemove.rawValue
    }
    #expect(removals.map(\.to) == [Self.carolGroupDID, Self.daveGroupDID, Self.bobGroupDID])
  }

  @Test("should ignore everything from the group once the creator removed us")
  func ignoresEverythingOnceRemoved() async throws {
    // Given Bob removed us
    try await givenGroup(creator: Self.bobGroupDID)
    try await harness.handle(remove(from: Self.bobGroupDID, did: Self.ourGroupDID))

    // When his roster and a second removal still arrive
    let roster = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: [
        GroupMember(name: "Bobo", groupDid: Self.bobGroupDID),
        GroupMember(name: "Alice", groupDid: Self.ourGroupDID),
      ])
    let again = try await recordRemoved(Self.bobGroupDID, Self.ourGroupDID)

    // Then neither brings the group back
    _ = try groupFailure(roster)
    #expect(again == .notOurGroup)
    #expect(try await harness.conversations.getConversationById(Self.groupID)?.status == "CLOSED")
    #expect(try await harness.members.getSelfMember(groupId: Self.groupID) == nil)
  }

  @Test("should read a group we left as left, not removed")
  func readsALeftGroupAsLeft() async throws {
    // Given
    try await givenGroup(creator: Self.bobGroupDID)

    // When we leave it ourselves
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))

    // Then
    #expect(try await removedFrom().isEmpty)
  }
}
