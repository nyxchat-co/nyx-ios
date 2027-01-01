import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// The tests of `GroupRepositoryImplRemoveTests` on learning who created the group; receiving: before we know the creator; removing a member as the creator.
extension GroupRepositoryImplRemoveTests {
  // MARK: - Learning who created the group

  @Test("should record the creator an invite names when it is accepted")
  func recordsTheCreatorAnInviteNames() async throws {
    // Given Bob invites us to his group and says he created it
    try await givenDirectChatWithBob()
    givenJoinMocks()
    _ = try groupSuccess(
      await harness.repository.storeIncomingInvite(invite(adminDid: Self.bobGroupDID)))
    let pending = try await harness.invites.getPendingIncomingInvitesSnapshot()
    try #require(pending.count == 1)
    let stored = pending[0]
    #expect(stored.adminDid == Self.bobGroupDID)

    // When we accept
    _ = try groupSuccess(
      await harness.repository.acceptIncomingInvite(inviteId: stored.id, ourDisplayName: "Alice"))

    // Then our own row names him as the creator, and we did not create the group
    #expect(try await harness.members.getAdminDid(groupId: Self.groupID) == Self.bobGroupDID)
    #expect(try await isGroupCreator(Self.groupID) == false)
  }

  @Test("should learn the creator from the roster of the member we joined through, once")
  func learnsTheCreatorFromTheRosterOnce() async throws {
    // Given we joined through Bob from an invite that named no creator
    try await joinThroughBobWithoutACreator()
    #expect(try await harness.members.getAdminDid(groupId: Self.groupID) == nil)

    // When Bob's roster marks Carol as the creator
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Bobo", Self.bobGroupDID), ("Caty", Self.carolGroupDID),
        ("Alice", Self.ourGroupDID), admin: Self.carolGroupDID))

    // Then she is recorded
    #expect(try await harness.members.getAdminDid(groupId: Self.groupID) == Self.carolGroupDID)

    // And a later roster that marks somebody else changes nothing
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Bobo", Self.bobGroupDID), ("Caty", Self.carolGroupDID),
        ("Alice", Self.ourGroupDID), admin: Self.bobGroupDID))
    #expect(try await harness.members.getAdminDid(groupId: Self.groupID) == Self.carolGroupDID)
  }

  @Test(
    "should pass our roster naming the creator on to the members who joined through us once we learn it"
  )
  func passesTheRosterOnOnceTheCreatorIsLearnt() async throws {
    // Given we joined through Bob from an invite that named no creator, and Erin joined through us
    try await joinThroughBobWithoutACreator()
    try await harness.members.insertMember(
      member(
        Self.erinGroupDID, "Erin", addedAt: GroupHarness.now + 1, addedByDid: Self.ourGroupDID))

    // When Bob's roster marks Carol as the creator
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Bobo", Self.bobGroupDID), ("Caty", Self.carolGroupDID),
        ("Alice", Self.ourGroupDID), admin: Self.carolGroupDID))

    // Then our roster went to Erin alone, from our group DID, marking Carol as the creator
    let rosters = try harness.navia.packs.filter {
      try packedJSON($0.message).optString("type") == DIDCommType.groupMembers.rawValue
    }
    #expect(rosters.map(\.to) == [Self.erinGroupDID])
    try #require(rosters.count == 1)
    #expect(rosters[0].from == Self.ourGroupDID)
    #expect(try markedAdmins(rosters[0].message) == [Self.carolGroupDID])
    #expect(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID).isEmpty)

    // And a later roster from Bob, with the creator already known, sends nothing more
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Bobo", Self.bobGroupDID), ("Caty", Self.carolGroupDID),
        ("Alice", Self.ourGroupDID), admin: Self.carolGroupDID))
    #expect(harness.navia.packs.count == 1)
  }

  @Test("should not take the creator from a roster of anyone but the member we joined through")
  func takesTheCreatorOnlyFromTheMemberWeJoinedThrough() async throws {
    // Given we joined through Bob, who named no creator, and Carol is a member
    try await joinThroughBobWithoutACreator()
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Bobo", Self.bobGroupDID), ("Caty", Self.carolGroupDID),
        ("Alice", Self.ourGroupDID)))

    // When Carol's roster marks herself as the creator
    try await harness.handle(
      roster(
        from: Self.carolGroupDID, ("Bobo", Self.bobGroupDID), ("Caty", Self.carolGroupDID),
        ("Alice", Self.ourGroupDID), admin: Self.carolGroupDID))

    // Then nobody is recorded, and her removal of Bob is only kept, until a roster names the
    // creator
    #expect(try await harness.members.getAdminDid(groupId: Self.groupID) == nil)
    #expect(try await recordRemoved(Self.carolGroupDID, Self.bobGroupDID) == .pendingCreator)
    #expect(try await leftAt(Self.bobGroupDID) == nil)

    // And once Bob's roster names Bob as the creator, Carol's removal still removes nobody
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Bobo", Self.bobGroupDID), ("Caty", Self.carolGroupDID),
        ("Alice", Self.ourGroupDID), admin: Self.bobGroupDID))
    #expect(try await harness.members.getAdminDid(groupId: Self.groupID) == Self.bobGroupDID)
    #expect(try await leftAt(Self.bobGroupDID) == nil)
    #expect(try await kept() == [[Self.carolGroupDID, Self.bobGroupDID]])
  }

  @Test("should mark the creator in the roster we send")
  func marksTheCreatorInOurRoster() async throws {
    // Given we created the group, with Bob and Carol in it
    try await givenGroup(creator: Self.ourGroupDID)

    // When our roster goes out
    _ = try groupSuccess(await harness.repository.broadcastMemberList(groupId: Self.groupID))

    // Then only our own entry is marked
    let roster = try #require(
      try harness.navia.packs.first {
        try packedJSON($0.message).optString("type") == DIDCommType.groupMembers.rawValue
      })
    #expect(try markedAdmins(roster.message) == [Self.ourGroupDID])
  }

  // MARK: - Receiving: before we know the creator

  @Test(
    "should apply a kept removal once the roster of the member we joined through names its sender as the creator"
  )
  func appliesAKeptRemovalOnceTheCreatorIsNamed() async throws {
    // Given we joined through Bob, nobody has named the creator, and Bob's removal of Carol
    // arrived
    try await givenGroup(creator: nil)
    #expect(try await recordRemoved(Self.bobGroupDID, Self.carolGroupDID) == .pendingCreator)

    // When Bob's roster, sent before he removed her, still lists Carol and names Bob as the
    // creator
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Bobo", Self.bobGroupDID), ("Caty", Self.carolGroupDID),
        ("Alice", Self.ourGroupDID), ("Dave", Self.daveGroupDID), admin: Self.bobGroupDID))

    // Then the removal is applied as if it had come last, and nothing is kept any more
    #expect(try await harness.members.getAdminDid(groupId: Self.groupID) == Self.bobGroupDID)
    let carol = try #require(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.carolGroupDID))
    #expect(carol.leftAt != nil)
    #expect(carol.leftReason == "REMOVED")
    #expect(
      try await participants().map(\.userId)
        == [Self.ourGroupDID, Self.bobGroupDID, Self.daveGroupDID])
    #expect(
      !(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID)
        .contains(Self.carolGroupDID)))
    #expect(try await kept().isEmpty)
  }

  @Test(
    "should keep out a member we did not know yet whose kept removal the creator sent, once a roster adds them"
  )
  func keepsOutAnUnknownMemberWhoseKeptRemovalApplies() async throws {
    // Given the removal of Frank, whom no roster has named yet, arrives before the creator is
    // known
    try await givenGroup(creator: nil)
    #expect(try await recordRemoved(Self.bobGroupDID, Self.frankGroupDID) == .pendingCreator)

    // When Bob's roster lists Frank and names Bob as the creator
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Bobo", Self.bobGroupDID), ("Alice", Self.ourGroupDID),
        ("Frank", Self.frankGroupDID), admin: Self.bobGroupDID))

    // Then Frank is a removal's tombstone, and nothing routes to him
    #expect(try await leftReason(Self.frankGroupDID) == "REMOVED")
    #expect(!(try await otherMemberDids().contains(Self.frankGroupDID)))
    #expect(try await kept().isEmpty)
  }

  @Test("should apply no kept removal from somebody the roster does not name as the creator")
  func appliesNoKeptRemovalFromANonCreator() async throws {
    // Given Dave's removal of Carol arrived while nobody had named the creator
    try await givenGroup(creator: nil)
    #expect(try await recordRemoved(Self.daveGroupDID, Self.carolGroupDID) == .pendingCreator)

    // When Bob's roster names Bob as the creator
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Bobo", Self.bobGroupDID), ("Caty", Self.carolGroupDID),
        ("Alice", Self.ourGroupDID), ("Dave", Self.daveGroupDID), admin: Self.bobGroupDID))

    // Then Carol stays, and the removal waits: Dave may yet be named as the next admin
    #expect(try await leftAt(Self.carolGroupDID) == nil)
    #expect(try await kept() == [[Self.daveGroupDID, Self.carolGroupDID]])
  }

  @Test("should keep nothing a sender could never send as the creator")
  func keepsNothingFromAnImpossibleCreator() async throws {
    // Given nobody has named the creator, Carol has left, and we hold a DID in another group
    try await givenGroup(creator: nil)
    _ = try groupSuccess(
      await harness.repository.recordMemberLeft(
        groupId: Self.groupID, memberGroupDid: Self.carolGroupDID))
    try await harness.members.insertMember(
      member(Self.ourOtherGroupDID, "Alice", groupId: Self.otherGroupID, isSelf: true))

    // Then a sender who left, a removal naming its own sender, a member already gone and our DID
    // elsewhere are refused at once
    #expect(try await recordRemoved(Self.carolGroupDID, Self.daveGroupDID) == .notCreator)
    #expect(try await recordRemoved(Self.bobGroupDID, Self.bobGroupDID) == .namesCreator)
    #expect(try await recordRemoved(Self.bobGroupDID, Self.carolGroupDID) == .alreadyGone)
    #expect(try await recordRemoved(Self.bobGroupDID, Self.ourOtherGroupDID) == .didInUse)
    #expect(try await recordRemoved(Self.ourGroupDID, Self.daveGroupDID) == .ourOwnDid)
    #expect(try await kept().isEmpty)
  }

  @Test("should keep at most the newest removals of one member")
  func keepsAtMostTheNewestRemovalsOfOneMember() async throws {
    // Given nobody has named the creator, and Carol's removal of Dave is kept first
    try await givenGroup(creator: nil)
    let max = AppConstants.Group.maxPendingRemovalsPerMember
    #expect(try await recordRemoved(Self.carolGroupDID, Self.daveGroupDID) == .pendingCreator)

    // When more removals than the bound arrive from Bob, each of another unknown DID
    let removed = (0..<(max + 3)).map { "did:key:zUnknown\(Self.padded($0))" }
    for did in removed {
      #expect(try await recordRemoved(Self.bobGroupDID, did) == .pendingCreator)
    }

    // Then Bob's oldest three went, in order, and Carol's stayed
    #expect(
      try await kept()
        == [[Self.carolGroupDID, Self.daveGroupDID]]
        + removed.dropFirst(3).map { [Self.bobGroupDID, $0] })
  }

  @Test(
    "should keep a current member's kept removal when unknown senders send more than the bound")
  func keepsAMembersKeptRemovalThroughAFlood() async throws {
    // Given nobody has named the creator, and Bob's removal of Carol is kept
    try await givenGroup(creator: nil)
    #expect(try await recordRemoved(Self.bobGroupDID, Self.carolGroupDID) == .pendingCreator)

    // When senders the group has no row for, minted for the purpose, flood it with removals of
    // random DIDs, more than either bound
    let max = Swift.max(
      AppConstants.Group.maxPendingRemovalsPerMember,
      AppConstants.Group.maxPendingRemovalsFromNonMembers)
    let flood = (0..<(max + 3)).map {
      ["did:key:zMinted\(Self.padded($0))", "did:key:zRandom\(Self.padded($0))"]
    }
    for pair in flood {
      #expect(try await recordRemoved(pair[0], pair[1]) == .pendingCreator)
    }

    // Then Bob's removal is still kept, beside only the newest of the flood
    #expect(
      try await kept()
        == [[Self.bobGroupDID, Self.carolGroupDID]]
        + flood.suffix(AppConstants.Group.maxPendingRemovalsFromNonMembers))

    // And once Bob's roster names Bob as the creator, Carol is removed and the flood discarded
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Bobo", Self.bobGroupDID), ("Caty", Self.carolGroupDID),
        ("Alice", Self.ourGroupDID), ("Dave", Self.daveGroupDID), admin: Self.bobGroupDID))
    #expect(try await leftReason(Self.carolGroupDID) == "REMOVED")
    #expect(!(try await otherMemberDids().contains(Self.carolGroupDID)))
    #expect(try await kept().isEmpty)
  }

  @Test("should close the group once a roster names the creator whose kept removal named us")
  func closesTheGroupOnceTheKeptRemovalOfUsApplies() async throws {
    // Given Bob's removal of us arrived while nobody had named the creator
    try await givenGroup(creator: nil)
    #expect(try await recordRemoved(Self.bobGroupDID, Self.ourGroupDID) == .pendingCreator)
    #expect(try await harness.conversations.getConversationById(Self.groupID)?.status == "ACTIVE")

    // When Bob's roster names Bob as the creator
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Bobo", Self.bobGroupDID), ("Caty", Self.carolGroupDID),
        ("Alice", Self.ourGroupDID), admin: Self.bobGroupDID))

    // Then the group is closed as a removal from the creator closes it
    #expect(try await harness.conversations.getConversationById(Self.groupID)?.status == "CLOSED")
    #expect(try await harness.members.getSelfMember(groupId: Self.groupID) == nil)
    #expect(try await removedFrom() == [Self.groupID])
    #expect(try await kept().isEmpty)
    #expect(harness.advertiser.advertisedLater == [Self.ourGroupDID])

    // And nothing went out: nobody joined through us
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  @Test(
    "should send the leave, and no roster, to a member who joined through us once a roster names the creator whose kept removal named us"
  )
  func sendsOnlyTheLeaveOnceTheKeptRemovalOfUsApplies() async throws {
    // Given Erin joined through our invite, nobody had named the creator, and Bob's removal of us
    // arrived; Carol and Dave are still owed a roster
    try await givenGroup(creator: nil)
    try await harness.members.insertMember(
      member(Self.erinGroupDID, "Erin", addedAt: 5_000, addedByDid: Self.ourGroupDID))
    #expect(try await recordRemoved(Self.bobGroupDID, Self.ourGroupDID) == .pendingCreator)

    // When Bob's roster names Bob as the creator, which would otherwise queue our roster for Erin
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Bobo", Self.bobGroupDID), ("Caty", Self.carolGroupDID),
        ("Alice", Self.ourGroupDID), admin: Self.bobGroupDID))

    // Then the group is closed, and no roster is queued for anybody
    #expect(try await harness.conversations.getConversationById(Self.groupID)?.status == "CLOSED")
    #expect(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID).isEmpty)

    // And the closing advertise went out, then exactly one frame: the leave, from our group DID to
    // Erin, with nothing left queued
    #expect(harness.advertiser.advertisedLater == [Self.ourGroupDID])
    let packs = harness.navia.packs
    try #require(packs.count == 1)
    #expect(try packedJSON(packs[0].message).optString("type") == DIDCommType.groupLeave.rawValue)
    #expect(packs[0].from == Self.ourGroupDID)
    #expect(packs[0].to == Self.erinGroupDID)
    #expect(harness.sentMessages.contains(Self.packedFor(Self.erinGroupDID)))
    #expect(try await harness.repository.getGroupsWithPendingLeave().isEmpty)
  }

  @Test("should drop what was kept for a group we leave")
  func dropsWhatWasKeptForAGroupWeLeave() async throws {
    // Given a removal is kept for a group whose creator we do not know
    try await givenGroup(creator: nil)
    _ = try await recordRemoved(Self.bobGroupDID, Self.carolGroupDID)

    // When we leave the group
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))

    // Then nothing is kept any more
    #expect(try await kept().isEmpty)
  }

  // MARK: - Removing a member as the creator

  @Test(
    "should queue the removal for every member, the removed one included, and tell each from our group DID"
  )
  func queuesTheRemovalForEveryMember() async throws {
    // Given we created the group with Bob, Carol and Dave
    try await givenGroup(creator: Self.ourGroupDID)

    // When we remove Carol
    let result = await harness.repository.removeMember(
      groupId: Self.groupID, memberGroupDid: Self.carolGroupDID)

    // Then her row is a REMOVED tombstone, and the participants and roster queue follow
    #expect(try groupSuccess(result) == GroupFanOutResult(sent: 3, queued: 0))
    #expect(try await leftReason(Self.carolGroupDID) == "REMOVED")
    #expect(!(try await participants().map(\.userId).contains(Self.carolGroupDID)))
    #expect(
      try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID)
        == [Self.daveGroupDID])

    // And Bob, Carol and Dave each got a group-remove naming her, from our group DID
    let packs = harness.navia.packs
    #expect(Set(packs.map(\.to)) == [Self.bobGroupDID, Self.carolGroupDID, Self.daveGroupDID])
    for pack in packs {
      #expect(pack.from == Self.ourGroupDID)
      let json = try packedJSON(pack.message)
      #expect(json.optString("type") == DIDCommType.groupRemove.rawValue)
      #expect(json.optString("from") == Self.ourGroupDID)
      let body = try #require(json.optJSONObject("body"))
      #expect(body.optString("group_id") == Self.groupID)
      #expect(body.optString("did") == Self.carolGroupDID)
      #expect(body.count == 2)
    }
    #expect(harness.sentMessages.contains(Self.packedFor(Self.carolGroupDID)))
    #expect(try await harness.repository.getGroupsWithPendingRemove().isEmpty)
  }

  @Test("should remove a member who moved when named by the DID they moved from")
  func removesAMovedMember() async throws {
    try await givenGroup(creator: Self.ourGroupDID)
    let moved = "did:key:zCarolNewGroupDid000"
    try await harness.members.moveDid(
      groupId: Self.groupID, from: Self.carolGroupDID, to: moved, at: 5_000)

    _ = await harness.repository.removeMember(
      groupId: Self.groupID, memberGroupDid: Self.carolGroupDID)

    #expect(try await leftReason(moved) == "REMOVED")
  }

  @Test(
    "should keep the removal queued while offline and deliver it, to the removed member too, on the next connection"
  )
  func keepsTheRemovalQueuedWhileOffline() async throws {
    // Given we removed Carol while offline
    try await givenGroup(creator: Self.ourGroupDID)
    harness.webSocket.connected = false
    #expect(
      try groupSuccess(
        await harness.repository.removeMember(
          groupId: Self.groupID, memberGroupDid: Self.carolGroupDID))
        == GroupFanOutResult(sent: 0, queued: 3))
    #expect(try await leftReason(Self.carolGroupDID) == "REMOVED")
    #expect(try await harness.repository.getGroupsWithPendingRemove() == [Self.groupID])
    #expect(harness.sentMessages.isEmpty)

    // When the connection comes back and the sweep replays the queue
    harness.webSocket.connected = true
    let replay = await harness.repository.resendPendingRemove(groupId: Self.groupID)

    // Then every member got it, Carol included, and nothing is left queued
    #expect(try groupSuccess(replay) == GroupFanOutResult(sent: 3, queued: 0))
    #expect(harness.sentMessages.contains(Self.packedFor(Self.carolGroupDID)))
    #expect(try await harness.repository.getGroupsWithPendingRemove().isEmpty)
  }

  @Test("should keep a member queued whose removal could not be packed, and reach them on a retry")
  func keepsAnUnpackedMemberQueued() async throws {
    // Given packing for Carol fails once
    try await givenGroup(creator: Self.ourGroupDID)
    harness.navia.answerPacks { pack in
      if pack.to == Self.carolGroupDID { throw TestFailure("no key") }
      return Self.packedFor(pack.to)
    }

    // When we remove her
    let first = try groupSuccess(
      await harness.repository.removeMember(
        groupId: Self.groupID, memberGroupDid: Self.carolGroupDID))

    // Then she alone stays queued, and the retry reaches her
    #expect(first == GroupFanOutResult(sent: 2, queued: 1))
    #expect(
      try await harness.removeOutbox.getQueued(groupId: Self.groupID).map(\.recipientDid)
        == [Self.carolGroupDID])
    harness.navia.answerPacks { Self.packedFor($0.to) }
    #expect(
      try groupSuccess(await harness.repository.resendPendingRemove(groupId: Self.groupID))
        == GroupFanOutResult(sent: 1, queued: 0))
    #expect(harness.sentMessages.contains(Self.packedFor(Self.carolGroupDID)))
  }

  @Test("should refuse to remove anyone from a group we did not create, and change nothing")
  func refusesToRemoveFromAGroupWeDidNotCreate() async throws {
    try await givenGroup(creator: Self.bobGroupDID)
    let result = await harness.repository.removeMember(
      groupId: Self.groupID, memberGroupDid: Self.carolGroupDID)
    _ = try groupFailure(result)
    try await expectNothingChanged()
    #expect(try await harness.removeOutbox.getQueued(groupId: Self.groupID).isEmpty)
    #expect(harness.navia.packs.isEmpty)
  }

  @Test(
    "should refuse to remove ourselves, somebody who is not a member, or a member who already left")
  func refusesToRemoveUsStrangersOrLeftMembers() async throws {
    // Given we created the group, and Dave left it
    try await givenGroup(creator: Self.ourGroupDID)
    _ = try groupSuccess(
      await harness.repository.recordMemberLeft(
        groupId: Self.groupID, memberGroupDid: Self.daveGroupDID))

    // Then
    for did in [Self.ourGroupDID, Self.malloryGroupDID, Self.daveGroupDID] {
      _ = try groupFailure(
        await harness.repository.removeMember(groupId: Self.groupID, memberGroupDid: did))
    }
    #expect(try await leftReason(Self.daveGroupDID) == "LEFT")
    #expect(try await harness.removeOutbox.getQueued(groupId: Self.groupID).isEmpty)
  }

  @Test("should refuse to remove anyone from a group we already left")
  func refusesToRemoveFromALeftGroup() async throws {
    // Given we created the group and left it
    try await givenGroup(creator: Self.ourGroupDID)
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))

    // Then
    _ = try groupFailure(
      await harness.repository.removeMember(
        groupId: Self.groupID, memberGroupDid: Self.carolGroupDID))
    #expect(try await harness.removeOutbox.getQueued(groupId: Self.groupID).isEmpty)
  }

  @Test("should send an earlier removal to a member a roster adds after it")
  func sendsAnEarlierRemovalToALaterMember() async throws {
    // Given we created the group and removed Carol while offline
    try await givenGroup(creator: Self.ourGroupDID)
    harness.webSocket.connected = false
    _ = try groupSuccess(
      await harness.repository.removeMember(
        groupId: Self.groupID, memberGroupDid: Self.carolGroupDID))

    // When Bob, who has not seen the removal, adds Frank, and his roster still lists Carol
    harness.webSocket.connected = true
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Alice", Self.ourGroupDID), ("Bobo", Self.bobGroupDID),
        ("Caty", Self.carolGroupDID), ("Dave", Self.daveGroupDID), ("Frank", Self.frankGroupDID)))

    // Then Frank is a member, Carol stays removed
    #expect(
      try await otherMemberDids() == [Self.bobGroupDID, Self.daveGroupDID, Self.frankGroupDID])
    #expect(try await leftReason(Self.carolGroupDID) == "REMOVED")

    // And Frank got the removal of Carol from our group DID, with the members it was owed to
    // before
    let removals = try harness.navia.packs.filter {
      try packedJSON($0.message).optString("type") == DIDCommType.groupRemove.rawValue
    }
    #expect(
      Set(removals.map(\.to))
        == [Self.bobGroupDID, Self.carolGroupDID, Self.daveGroupDID, Self.frankGroupDID])
    let toFrank = removals.filter { $0.to == Self.frankGroupDID }
    try #require(toFrank.count == 1)
    #expect(toFrank[0].from == Self.ourGroupDID)
    #expect(
      try packedJSON(toFrank[0].message).optJSONObject("body")?.optString("did")
        == Self.carolGroupDID)
    #expect(try await harness.repository.getGroupsWithPendingRemove().isEmpty)
  }

  @Test("should queue no removal for a roster that adds nobody")
  func queuesNoRemovalForARosterThatAddsNobody() async throws {
    // Given we created the group and removed Carol
    try await givenGroup(creator: Self.ourGroupDID)
    _ = try groupSuccess(
      await harness.repository.removeMember(
        groupId: Self.groupID, memberGroupDid: Self.carolGroupDID))
    harness.navia.clearCalls()

    // When Bob's roster adds nobody
    try await harness.handle(
      roster(
        from: Self.bobGroupDID, ("Alice", Self.ourGroupDID), ("Bobo", Self.bobGroupDID),
        ("Caty", Self.carolGroupDID), ("Dave", Self.daveGroupDID)))

    // Then nothing is queued or sent
    #expect(harness.navia.packs.isEmpty)
    #expect(try await harness.repository.getGroupsWithPendingRemove().isEmpty)
  }

  @Test(
    "should queue no removal for the members a roster adds in a group somebody else created")
  func queuesNoRemovalInAGroupSomebodyElseCreated() async throws {
    // Given Bob created the group and removed Carol
    try await givenGroup(creator: Self.bobGroupDID)
    try await harness.handle(remove(from: Self.bobGroupDID, did: Self.carolGroupDID))

    // When Dave's roster adds Frank
    try await harness.handle(
      roster(
        from: Self.daveGroupDID, ("Alice", Self.ourGroupDID), ("Bobo", Self.bobGroupDID),
        ("Dave", Self.daveGroupDID), ("Frank", Self.frankGroupDID)))

    // Then Frank is a member, and telling him is the creator's job, not ours
    #expect(try await otherMemberDids().contains(Self.frankGroupDID))
    #expect(try await harness.removeOutbox.getQueued(groupId: Self.groupID).isEmpty)
    #expect(harness.navia.packs.isEmpty)
  }

  @Test("should send a removal still owed before our leave")
  func sendsAnOwedRemovalBeforeOurLeave() async throws {
    // Given we removed Carol while offline
    try await givenGroup(creator: Self.ourGroupDID)
    harness.webSocket.connected = false
    _ = try groupSuccess(
      await harness.repository.removeMember(
        groupId: Self.groupID, memberGroupDid: Self.carolGroupDID))

    // When we are back online and leave the group
    harness.webSocket.connected = true
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))

    // Then the removal went to all three first, and only then the leave to the two who remain
    let packs = harness.navia.packs
    let removal = DIDCommType.groupRemove.rawValue
    let leave = DIDCommType.groupLeave.rawValue
    #expect(
      try packs.map { try packedJSON($0.message).optString("type") }
        == [removal, removal, removal, leave, leave])
    #expect(Set(packs.dropFirst(3).map(\.to)) == [Self.bobGroupDID, Self.daveGroupDID])
    #expect(try await harness.repository.getGroupsWithPendingRemove().isEmpty)
    #expect(try await harness.repository.getGroupsWithPendingLeave().isEmpty)
  }

  @Test("should keep the session of a member we removed until the removal reached them")
  func keepsTheSessionOfAMemberWeRemovedUntilTheRemovalReachedThem() async throws {
    // Given we removed Carol while offline: the frame that tells her still has to be packed
    try await givenGroup(creator: Self.ourGroupDID)
    harness.webSocket.connected = false
    _ = try groupSuccess(
      await harness.repository.removeMember(
        groupId: Self.groupID, memberGroupDid: Self.carolGroupDID))
    #expect(peersRemoved().isEmpty)

    // And packing it for her fails once more on the reconnect
    harness.navia.answerPacks { pack in
      if pack.to == Self.carolGroupDID { throw TestFailure("no session") }
      return Self.packedFor(pack.to)
    }
    harness.webSocket.connected = true
    _ = try groupSuccess(await harness.repository.resendPendingRemove(groupId: Self.groupID))
    #expect(peersRemoved().isEmpty)
    #expect(
      try await harness.removeOutbox.getQueued(groupId: Self.groupID).map(\.recipientDid)
        == [Self.carolGroupDID])

    // When the removal reaches her
    harness.navia.answerPacks { Self.packedFor($0.to) }
    _ = try groupSuccess(await harness.repository.resendPendingRemove(groupId: Self.groupID))

    // Then her session goes, once, and only hers
    #expect(peersRemoved() == [[Self.carolGroupDID]])
  }

  @Test("should drop the session of the member we removed once the first delivery reached them")
  func dropsTheSessionOfAMemberWeRemovedOnceTheFirstDeliveryReachedThem() async throws {
    // Given we created the group
    try await givenGroup(creator: Self.ourGroupDID)

    // When we remove Carol and the removal goes out at once
    _ = try groupSuccess(
      await harness.repository.removeMember(
        groupId: Self.groupID, memberGroupDid: Self.carolGroupDID))

    // Then her session goes after the send, and nobody else's
    #expect(harness.sentMessages.contains(Self.packedFor(Self.carolGroupDID)))
    #expect(peersRemoved() == [[Self.carolGroupDID]])
  }

  @Test(
    "should owe the removal to our other devices, and not remove a member they cannot be told of")
  func owesTheRemovalToOurOtherDevices() async throws {
    try await givenGroup(creator: Self.ourGroupDID)
    let sync = RecordingSync()
    harness.repository.setSyncRecorder(sync)

    sync.failing = true
    _ = try groupFailure(
      await harness.repository.removeMember(
        groupId: Self.groupID, memberGroupDid: Self.carolGroupDID))
    #expect(try await leftReason(Self.carolGroupDID) == nil)
    #expect(try await harness.removeOutbox.getAllQueued().isEmpty)

    sync.failing = false
    _ = try groupSuccess(
      await harness.repository.removeMember(
        groupId: Self.groupID, memberGroupDid: Self.carolGroupDID))
    #expect(sync.calls == ["removed \(Self.carolGroupDID) -", "flush \(Self.groupID)"])
  }

  @Test(
    "should keep out a member only our other device knew, unless their DID is somebody's here or there are too many of them"
  )
  func keepsOutAMemberOnlyOurOtherDeviceKnew() async throws {
    try await givenGroup(creator: Self.ourGroupDID)
    let heard = HeardAction(id: "r1", at: 5)
    func removed(_ did: String) async -> AppResult<GroupFanOutResult> {
      await harness.repository.removeMember(
        groupId: Self.groupID, memberGroupDid: did, heard: heard)
    }

    _ = try groupSuccess(await removed(Self.erinGroupDID))
    let roster = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.ourGroupDID,
      members: [GroupMember(name: "Erin", groupDid: Self.erinGroupDID)], receivedAt: nil, own: true)
    _ = try groupSuccess(roster)
    #expect(try await leftReason(Self.erinGroupDID) == "REMOVED")
    #expect(harness.navia.packs.isEmpty, "nobody is told: the other device did")

    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.otherGroupID, groupDid: Self.frankGroupDID, displayName: "Frank", addedAt: 1))
    _ = try groupFailure(await removed(Self.frankGroupDID))

    for index in 0..<120 { _ = await removed("did:key:zUnknown\(index)") }
    #expect(try await harness.members.getRemovedMemberDids(groupId: Self.groupID).count == 100)
  }

  @Test("should add the members our main device lists, and never bring back one who was removed")
  func addsTheMembersOurMainDeviceLists() async throws {
    try await givenGroup(creator: Self.ourGroupDID)
    _ = try groupSuccess(
      await harness.repository.removeMember(
        groupId: Self.groupID, memberGroupDid: Self.carolGroupDID))
    let listed = [
      GroupMember(name: "Alice", groupDid: Self.ourGroupDID),
      GroupMember(name: "Caty", groupDid: Self.carolGroupDID),
      GroupMember(name: "Erin", groupDid: Self.erinGroupDID),
    ]

    _ = try groupFailure(
      await harness.repository.updateGroupMembers(
        groupId: Self.groupID, senderGroupDid: Self.ourGroupDID, members: listed, receivedAt: nil,
        own: false))
    _ = try groupSuccess(
      await harness.repository.updateGroupMembers(
        groupId: Self.groupID, senderGroupDid: Self.ourGroupDID, members: listed, receivedAt: nil,
        own: true))

    #expect(
      try await Set(harness.members.getOtherMemberDids(groupId: Self.groupID))
        == [Self.bobGroupDID, Self.daveGroupDID, Self.erinGroupDID])
  }

  @Test("should observe whether we created the group")
  func observesWhetherWeCreatedTheGroup() async throws {
    try await givenGroup(creator: Self.ourGroupDID)
    #expect(try await isGroupCreator(Self.groupID) == true)
    #expect(try await isGroupCreator(Self.otherGroupID) == false)
  }
}
