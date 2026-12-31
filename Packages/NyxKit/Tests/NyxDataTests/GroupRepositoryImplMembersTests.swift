import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// The member-list and invite-intake sides of `GroupRepositoryImpl`. Ported from nyx-android's
/// `GroupRepositoryImplMembersTest`.
///
/// The roster is the mechanism by which a DID becomes a valid message sender in a group, so most
/// of what is pinned here is refusal: rosters from non-members, invites from strangers, duplicate
/// accepts that would destroy an existing group's history, and group DIDs this device already
/// holds somewhere else. Inbound group traffic routes by `from` alone, so a group DID that two
/// groups (or a group and a pairwise chat) share would let one of them capture the other's
/// messages.
///
/// The stores are the real ones over a real database, so what the Android test verifies as DAO
/// calls is read back here as rows: what a roster or an accept inserted, which invite was stored
/// and with what status. Whether a check shares the transaction with the write it guards shows in
/// what a write committed right before that transaction opens changes, and whether two writes
/// share one in whether both roll back when it fails as it ends.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplMembersTests {
  static let groupID = "group-uuid-1"
  static let ourGroupDID = "did:key:zOurGroupDid000000000"
  static let bobGroupDID = "did:key:zBobGroupDid000000000"
  static let carolGroupDID = "did:key:zCarolGroupDid0000000"
  static let malloryGroupDID = "did:key:zMalloryGroupDid00000"
  static let inviterPairwiseDID = "did:key:zInviterPairwise00000"
  static let ourPairwiseDID = "did:key:zOurPairwise000000000"
  static let ourOtherGroupDID = "did:key:zOurOtherGroupDid0000000"
  static let otherGroupID = "group-uuid-2"
  static let inviteRowID = "invite-row-1"
  static let nonce = "nonce-aa1"
  static let inviteePairwiseDID = "did:key:zInviteePairwise00000"

  let harness: GroupHarness

  init() throws {
    harness = try GroupHarness()
  }

  // MARK: - Roster authorisation

  @Test("should reject a roster from a DID that is not a member of the group")
  func rejectsARosterFromANonMember() async throws {
    // Given we are in the group but the sender is a stranger to it
    try await harness.members.insertMember(member(Self.ourGroupDID, "Alice", isSelf: true))
    try await givenGroupConversation()
    let before = try await harness.conversations.getConversationById(Self.groupID)

    // When Mallory sends a roster that would write herself in
    let result = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.malloryGroupDID,
      members: [GroupMember(name: "Mallory", groupDid: Self.malloryGroupDID)])

    // Then nothing is written: a roster is how a DID becomes a valid sender
    _ = try groupFailure(result)
    #expect(try await memberDids() == [Self.ourGroupDID])
    #expect(try await harness.conversations.getConversationById(Self.groupID) == before)
  }

  @Test("should reject a roster whose sender is our own membership row")
  func rejectsARosterFromOurOwnRow() async throws {
    // Given a frame that appears to come from our own group DID
    try await harness.members.insertMember(member(Self.ourGroupDID, "Alice", isSelf: true))

    // When
    let result = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.ourGroupDID,
      members: [GroupMember(name: "Mallory", groupDid: Self.malloryGroupDID)])

    // Then
    _ = try groupFailure(result)
    #expect(try await memberDids() == [Self.ourGroupDID])
  }

  @Test("should refuse a member update for a group we are not a member of")
  func refusesAnUpdateForAGroupWeAreNotIn() async throws {
    // Given no self row for this group id
    // When
    let result = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: [GroupMember(name: "Mallory", groupDid: Self.carolGroupDID)])

    // Then
    _ = try groupFailure(result)
    #expect(try await memberDids().isEmpty)
    #expect(try await harness.conversations.getConversationById(Self.groupID) == nil)
  }

  // MARK: - Roster application

  @Test("should insert unknown members from an authorised roster")
  func insertsUnknownMembers() async throws {
    // Given Bob is a known member and sends a roster naming Carol, who we do not know yet
    try await givenAuthorisedSender(Self.bobGroupDID)
    try await givenGroupConversation()

    // When
    let result = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: [
        GroupMember(name: "Alice", groupDid: Self.ourGroupDID),
        GroupMember(name: "Bobo", groupDid: Self.bobGroupDID),
        GroupMember(name: "Caty", groupDid: Self.carolGroupDID),
      ])

    // Then
    _ = try groupSuccess(result)
    #expect(try await insertedMemberDids() == [Self.carolGroupDID])
    let inserted = try #require(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.carolGroupDID))
    #expect(inserted.displayName == "Caty")
    #expect(!inserted.isSelf)
  }

  @Test(
    "should not bring back a DID a member moved away from, which a roster that has not heard of the move still lists"
  )
  func skipsARetiredDid() async throws {
    // Given Carol moved to a new group DID, so her old one is a retired tombstone here
    try await givenAuthorisedSender(Self.bobGroupDID)
    try await givenGroupConversation()
    _ = try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.groupID, groupDid: Self.carolGroupDID, displayName: "Caty", addedAt: 1_000,
        leftAt: 5_000, leftReason: GroupMemberLeftReason.moved.rawValue))

    // When Bob's stale roster still names it
    let result = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: [
        GroupMember(name: "Bobo", groupDid: Self.bobGroupDID),
        GroupMember(name: "Caty", groupDid: Self.carolGroupDID),
      ])

    // Then it stays a tombstone: no current member
    _ = try groupSuccess(result)
    #expect(try await insertedMemberDids().isEmpty)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.carolGroupDID)?
        .leftAt
        == 5_000)
  }

  @Test("should let the sender rename only themselves")
  func letsTheSenderRenameOnlyThemselves() async throws {
    // Given Bob sends a roster that renames both himself and Carol
    try await givenAuthorisedSender(Self.bobGroupDID)
    try await harness.members.insertMember(member(Self.carolGroupDID, "Caty"))
    try await givenGroupConversation()

    // When
    _ = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: [
        GroupMember(name: "Bob The Builder", groupDid: Self.bobGroupDID),
        GroupMember(name: "Not Carol", groupDid: Self.carolGroupDID),
      ])

    // Then Bob's own rename lands and his relabelling of Carol does not
    #expect(try await name(of: Self.bobGroupDID) == "Bob The Builder")
    #expect(try await name(of: Self.carolGroupDID) == "Caty")
  }

  @Test("should not let a roster rename a sender whose name came in a profile frame")
  func rosterKeepsARevisionedName() async throws {
    // Given Bob's name was set by a profile frame
    try await givenAuthorisedSender(Self.bobGroupDID)
    try await givenGroupConversation()
    _ = try await harness.members.setMemberName(
      groupId: Self.groupID, groupDid: Self.bobGroupDID, displayName: "Bob Profile", rev: 5)

    // When his roster carries another name
    _ = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: [GroupMember(name: "Bob Roster", groupDid: Self.bobGroupDID)])

    // Then the profile name stays
    #expect(try await name(of: Self.bobGroupDID) == "Bob Profile")
  }

  @Test("should never overwrite a known name with a blank one")
  func neverOverwritesANameWithABlankOne() async throws {
    // Given Bob sends a roster where his own name is blank
    try await givenAuthorisedSender(Self.bobGroupDID)
    try await givenGroupConversation()

    // When
    _ = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: [GroupMember(name: "", groupDid: Self.bobGroupDID)])

    // Then
    #expect(try await name(of: Self.bobGroupDID) == "Bobo")
    #expect(try await name(of: Self.ourGroupDID) == "Alice")
  }

  @Test("should leave our own membership row untouched")
  func leavesOurOwnRowUntouched() async throws {
    // Given the sender's copy of our name is stale
    try await givenAuthorisedSender(Self.bobGroupDID)
    try await givenGroupConversation()

    // When
    _ = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: [GroupMember(name: "Alice-old-name", groupDid: Self.ourGroupDID)])

    // Then
    #expect(try await insertedMemberDids().isEmpty)
    #expect(try await name(of: Self.ourGroupDID) == "Alice")
  }

  @Test("should mirror the roster onto the conversation participants")
  func mirrorsTheRosterOntoTheParticipants() async throws {
    // Given
    try await givenAuthorisedSender(Self.bobGroupDID)
    try await givenGroupConversation()

    // When
    _ = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: [GroupMember(name: "Bobo", groupDid: Self.bobGroupDID)])

    // Then every member group DID is a participant, and the creator keeps ADMIN
    let record = try #require(try await harness.conversations.getConversationById(Self.groupID))
    let participants = ConversationMapper.toDomainModel(record).participants
    #expect(participants.map(\.userId) == [Self.ourGroupDID, Self.bobGroupDID])
    #expect(participants.map(\.displayName) == ["Alice", "Bobo"])
    #expect(participants.first { $0.userId == Self.ourGroupDID }?.role == .admin)
    #expect(participants.first { $0.userId == Self.ourGroupDID }?.isCurrentUser == true)
    #expect(participants.first { $0.userId == Self.bobGroupDID }?.isCurrentUser == false)
  }

  @Test(
    "should write nothing when the same roster is applied again, so a replay does not bump the group"
  )
  func replayedRosterWritesNothing() async throws {
    // Given a roster that is applied once
    try await givenAuthorisedSender(Self.bobGroupDID)
    try await givenGroupConversation()
    let roster = [GroupMember(name: "Bobo", groupDid: Self.bobGroupDID)]
    _ = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID, members: roster)
    // The row is stamped at a time no later write could be taken for
    var stamped = try #require(try await harness.conversations.getConversationById(Self.groupID))
    stamped.timestamp = 42
    try await harness.conversations.updateConversation(stamped)

    // When the journal replays the frame
    _ = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID, members: roster)

    // Then the conversation row is as it was, and the group did not move up the list
    #expect(try await harness.conversations.getConversationById(Self.groupID) == stamped)
  }

  // MARK: - Roster: checks share the write transaction

  @Test("should write nothing for a roster whose group we left before the roster's transaction")
  func writesNothingForARosterWhoseGroupWeLeftFirst() async throws {
    // Given Bob's roster passed the handler while we were in the group, and our leave commits
    // before the roster's transaction: every current member row goes, ours included, and the
    // conversation is CLOSED with its participants kept, as applyOwnLeave writes
    try await givenAuthorisedSender(Self.bobGroupDID)
    try await givenGroupConversation(participant(Self.bobGroupDID, "Bobo", isCurrentUser: false))
    let participantsBefore = try await participantIds()
    let members = harness.members
    let conversations = harness.conversations
    harness.transactions.beforeNext {
      try await members.deleteCurrentMembersForGroup(groupId: Self.groupID)
      try await conversations.updateStatus(conversationId: Self.groupID, status: "CLOSED")
    }

    // When
    let result = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: [
        GroupMember(name: "Alice", groupDid: Self.ourGroupDID),
        GroupMember(name: "Bobo", groupDid: Self.bobGroupDID),
        GroupMember(name: "Caty", groupDid: Self.carolGroupDID),
      ])

    // Then no member comes back, and the closed chat still names our old DID as ours
    _ = try groupFailure(result)
    #expect(try await memberDids().isEmpty)
    #expect(try await harness.repository.findGroupIdByMemberDid(Self.bobGroupDID) == nil)
    #expect(try await harness.repository.findGroupIdByMemberDid(Self.carolGroupDID) == nil)
    #expect(try await participantIds() == participantsBefore)
    #expect(try await harness.conversations.getConversationById(Self.groupID)?.status == "CLOSED")
  }

  @Test("should write nothing for a roster whose sender left before the roster's transaction")
  func writesNothingForARosterWhoseSenderLeftFirst() async throws {
    // Given Bob's roster passed the handler while he was a member, and his leave commits before
    // the roster's transaction
    try await givenAuthorisedSender(Self.bobGroupDID)
    try await givenGroupConversation()
    let members = harness.members
    harness.transactions.beforeNext {
      try await members.markLeft(
        groupId: Self.groupID, groupDid: Self.bobGroupDID, leftAt: 2_000, reason: "LEFT")
    }

    // When his roster names Carol
    let result = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: [GroupMember(name: "Caty", groupDid: Self.carolGroupDID)])

    // Then she is not written in by somebody who is no longer a member
    _ = try groupFailure(result)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.carolGroupDID)
        == nil)
    #expect(try await memberDids() == [Self.ourGroupDID])
  }

  // MARK: - Group DID collisions: roster

  @Test("should skip a roster entry naming our group DID of another group and insert the rest")
  func skipsOurGroupDidOfAnotherGroup() async throws {
    // Given authorised Bob sends a roster that names our self DID from another group, next to
    // Carol, who is new
    try await givenAuthorisedSender(Self.bobGroupDID)
    try await harness.members.insertMember(
      member(Self.ourOtherGroupDID, "Alice", isSelf: true, groupId: Self.otherGroupID))
    try await givenGroupConversation()

    // When
    let result = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: [
        GroupMember(name: "Bobo", groupDid: Self.bobGroupDID),
        GroupMember(name: "Mallory", groupDid: Self.ourOtherGroupDID),
        GroupMember(name: "Caty", groupDid: Self.carolGroupDID),
      ])

    // Then the colliding entry never becomes a member of this group, and Carol still does
    _ = try groupSuccess(result)
    #expect(try await insertedMemberDids() == [Self.carolGroupDID])
  }

  @Test("should skip a roster entry naming a DIRECT peer's pairwise DID")
  func skipsADirectPeersPairwiseDid() async throws {
    // Given the roster names the pairwise DID of a contact we have a DIRECT chat with
    try await givenAuthorisedRosterNamingNewcomers()
    try await givenOtherConversation(peerName: "Bob from contacts")

    // When
    try await rosterFromBobNaming(Self.inviterPairwiseDID, Self.carolGroupDID)

    // Then that contact's 1:1 traffic cannot be pulled into the group
    #expect(try await insertedMemberDids() == [Self.carolGroupDID])
  }

  @Test("should skip a roster entry naming the DID a contact moved away from")
  func skipsAContactsFormerDid() async throws {
    // Given the roster names a DID a DIRECT chat of ours was on before its contact moved
    try await givenAuthorisedRosterNamingNewcomers()
    try await givenContactMovedAway(from: Self.inviterPairwiseDID)

    // When
    try await rosterFromBobNaming(Self.inviterPairwiseDID, Self.carolGroupDID)

    // Then
    #expect(try await insertedMemberDids() == [Self.carolGroupDID])
  }

  @Test("should skip a roster entry naming our own pairwise DID")
  func skipsOurOwnPairwiseDid() async throws {
    // Given the roster names the pairwise DID we use in a DIRECT chat
    try await givenAuthorisedRosterNamingNewcomers()
    try await givenOtherConversation(peerName: "Bob")

    // When
    try await rosterFromBobNaming(Self.ourPairwiseDID, Self.carolGroupDID)

    // Then
    #expect(try await insertedMemberDids() == [Self.carolGroupDID])
  }

  @Test("should skip a roster entry naming the mediator DID")
  func skipsTheMediatorDid() async throws {
    // Given
    try await givenAuthorisedRosterNamingNewcomers()

    // When
    try await rosterFromBobNaming(GroupHarness.mediatorDID, Self.carolGroupDID)

    // Then
    #expect(try await insertedMemberDids() == [Self.carolGroupDID])
  }

  @Test("should insert a roster entry whose DID only appears inside a peer-chosen display name")
  func insertsADidThatOnlyAppearsInADisplayName() async throws {
    // Given a contact who named themselves after Carol's group DID, so her DID is in the JSON
    try await givenAuthorisedRosterNamingNewcomers()
    try await givenOtherConversation(peerName: Self.carolGroupDID, peerDid: Self.malloryGroupDID)

    // When
    try await rosterFromBobNaming(Self.carolGroupDID)

    // Then the exact participant check clears her
    #expect(try await insertedMemberDids() == [Self.carolGroupDID])
  }

  @Test(
    "should check a roster's entries against one read of what is spoken for, not one query per entry"
  )
  func checksARosterAgainstWhatIsSpokenFor() async throws {
    // Given a roster naming three newcomers, one of them the pairwise DID of a contact
    try await givenAuthorisedRosterNamingNewcomers()
    try await givenOtherConversation(peerName: "Bob")

    // When
    let before = reads()
    try await rosterFromBobNaming(Self.carolGroupDID, Self.inviterPairwiseDID, Self.malloryGroupDID)

    // Then the contact's DID is still refused, from sets read once for the whole roster
    let made = reads() - before
    #expect(try await insertedMemberDids() == [Self.carolGroupDID, Self.malloryGroupDID])
    #expect(made.groupDidsOutside == 1)
    #expect(made.participantsOfOtherConversations == 1)
    #expect(made.groupDidUsedOutside == 0)
    #expect(made.anyConversationCandidates == 0)
  }

  @Test(
    "should read nothing about other groups or conversations for a roster of members we already know"
  )
  func insertsNothingForARosterOfKnownMembers() async throws {
    // Given Bob's roster names only us and himself
    try await givenAuthorisedSender(Self.bobGroupDID)
    try await givenGroupConversation()

    // When
    let before = reads()
    try await rosterFromBobNaming(Self.ourGroupDID, Self.bobGroupDID)

    // Then there was no new entry to clear, so nothing outside the group was read
    let made = reads() - before
    #expect(made.groupDidsOutside == 0)
    #expect(made.participantsOfOtherConversations == 0)
    #expect(try await insertedMemberDids().isEmpty)
  }

  // MARK: - Group DID collisions: accept

  @Test("should refuse an accept from a group DID used in another group")
  func refusesAnAcceptFromADidOfAnotherGroup() async throws {
    // Given our pending invite, and an accept from a DID another group already lists
    try await givenOurGroup()
    try await givenOutgoingInvite()
    try await harness.members.insertMember(
      member(Self.carolGroupDID, "Caty", groupId: Self.otherGroupID))

    // When
    let result = await accept(Self.carolGroupDID, "Caty")

    // Then nothing is written: the invite stays PENDING, no member, no roster obligation
    _ = try groupFailure(result)
    try await expectNothingAccepted()
  }

  @Test("should refuse an accept from a DIRECT peer's pairwise DID")
  func refusesAnAcceptFromAPairwiseDid() async throws {
    // Given
    try await givenOurGroup()
    try await givenOutgoingInvite()
    try await givenOtherConversation(peerName: "Bob")

    // When
    let result = await accept(Self.inviterPairwiseDID, "Bob")

    // Then
    _ = try groupFailure(result)
    try await expectNothingAccepted(accepter: Self.inviterPairwiseDID)
  }

  @Test("should record an accept from a DID this group already lists without checking elsewhere")
  func recordsAnAcceptFromAListedDid() async throws {
    // Given the accepter is already a member of this group, under a DID another group lists too;
    // the insert then keeps that row
    try await givenOurGroup()
    try await givenOutgoingInvite()
    try await harness.members.insertMember(member(Self.bobGroupDID, "Bobo"))
    try await harness.members.insertMember(
      member(Self.bobGroupDID, "Bobo", groupId: Self.otherGroupID))

    // When
    let result = await accept(Self.bobGroupDID, "Bobo")

    // Then
    _ = try groupSuccess(result)
    #expect(try await harness.invites.findInviteByNonce(Self.nonce)?.status == "ACCEPTED")
  }

  // MARK: - Accept: checks share the write transaction

  @Test(
    "should read the invite and check the accepter's DID in the transaction that adds the member")
  func checksTheAcceptInTheTransactionThatAddsTheMember() async throws {
    // Given our pending invite, and Bob already in the group, so the accept owes him the roster
    try await givenOurGroup()
    try await givenOutgoingInvite()
    try await harness.members.insertMember(member(Self.bobGroupDID, "Bobo"))

    // And an accept whose transaction fails as it ends leaves nothing behind: the member and the
    // roster are written inside that one transaction
    harness.transactions.failNextAtEnd()
    _ = try groupFailure(await accept(Self.carolGroupDID, "Caty"))
    try await expectNothingAccepted()

    // When
    let opened = harness.transactions.opened
    let result = await accept(Self.carolGroupDID, "Caty")

    // Then the accept ran in one transaction, which added the member and queued the roster
    _ = try groupSuccess(result)
    #expect(harness.transactions.opened - opened == 1)
    #expect(try await insertedMemberDids() == [Self.carolGroupDID])
    #expect(try await queued() == [Self.bobGroupDID, Self.carolGroupDID])
    #expect(try await harness.invites.findInviteByNonce(Self.nonce)?.status == "ACCEPTED")
  }

  @Test(
    "should refuse an accept whose DID another group claims just before the accept's transaction")
  func refusesAnAcceptWhoseDidIsClaimedFirst() async throws {
    // Given our pending invite, and a roster of another group that takes Carol's DID after the
    // handler found the invite but before this accept's transaction starts
    try await givenOurGroup()
    try await givenOutgoingInvite()
    let members = harness.members
    harness.transactions.beforeNext {
      try await members.insertMember(
        GroupMemberRecord(
          groupId: Self.otherGroupID, groupDid: Self.carolGroupDID, displayName: "Caty",
          addedAt: 1_000))
    }

    // When
    let result = await accept(Self.carolGroupDID, "Caty")

    // Then the check sees the claim and nothing is written: the invite stays PENDING, no member,
    // no roster obligation
    _ = try groupFailure(result)
    try await expectNothingAccepted()
  }

  @Test(
    "should refuse an accept whose invite is no longer pending when the accept's transaction runs")
  func refusesAnAcceptWhoseInviteWasSettledFirst() async throws {
    // Given the handler found the invite PENDING, and it was settled before this transaction
    try await givenOurGroup()
    try await givenOutgoingInvite()
    let before = try await harness.conversations.getConversationById(Self.groupID)
    let invites = harness.invites
    harness.transactions.beforeNext {
      try await invites.updateInviteStatusByNonce(nonce: Self.nonce, status: "ACCEPTED")
    }

    // When
    let result = await accept(Self.carolGroupDID, "Caty")

    // Then
    _ = try groupFailure(result)
    #expect(try await harness.invites.findInviteByNonce(Self.nonce)?.accepterGroupDid == nil)
    #expect(try await insertedMemberDids().isEmpty)
    #expect(try await queued().isEmpty)
    #expect(try await harness.conversations.getConversationById(Self.groupID) == before)
  }

  @Test(
    "should write nothing for an accept whose group was deleted before the accept's transaction")
  func writesNothingForAnAcceptWhoseGroupWasDeleted() async throws {
    // Given the handler found the invite, and deleting the group took the invite with it
    try await givenOurGroup()
    try await givenOutgoingInvite()
    let invites = harness.invites
    harness.transactions.beforeNext {
      try await invites.deleteInvitesForGroup(groupId: Self.groupID)
    }

    // When
    let result = await accept(Self.carolGroupDID, "Caty")

    // Then no member lands in a group that is gone
    _ = try groupFailure(result)
    #expect(try await insertedMemberDids().isEmpty)
    #expect(try await queued().isEmpty)
  }
}

/// The counts of `GroupRepositoryImplMembersTests.reads()`: Android's `getGroupDidsOutside`,
/// `getParticipantsOfOtherConversations`, `isGroupDidUsedOutside` and
/// `findAnyConversationCandidates`.
struct RosterCheckReads {
  var groupDidsOutside: Int
  var participantsOfOtherConversations: Int
  var groupDidUsedOutside: Int
  var anyConversationCandidates: Int

  static func - (after: Self, before: Self) -> Self {
    Self(
      groupDidsOutside: after.groupDidsOutside - before.groupDidsOutside,
      participantsOfOtherConversations: after.participantsOfOtherConversations
        - before.participantsOfOtherConversations,
      groupDidUsedOutside: after.groupDidUsedOutside - before.groupDidUsedOutside,
      anyConversationCandidates: after.anyConversationCandidates - before.anyConversationCandidates)
  }
}
