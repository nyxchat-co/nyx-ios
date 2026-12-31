import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// The tests of `GroupRepositoryImplMembersTests` on incoming invite intake; group DID collisions: accepting a stored invite; duplicate accept; invitee lookup; inbound routing lookup; helpers.
extension GroupRepositoryImplMembersTests {
  // MARK: - Incoming invite intake

  @Test("should drop an invite from a DID we have no chat with")
  func dropsAnInviteFromAStranger() async throws {
    // Given a stranger: no DIRECT conversation behind the pairwise DID
    // When
    let result = await harness.repository.storeIncomingInvite(
      incomingInvite(inviterName: "Totally Alice"))

    // Then nothing is stored: their chosen names would otherwise reach a full-screen modal
    _ = try groupSuccess(result)
    #expect(try await storedInvite() == nil)
  }

  @Test("should drop an invite whose DID only appears inside a peer-chosen display name")
  func dropsAnInviteWhoseDidIsOnlyADisplayName() async throws {
    // Given a contact who named themselves after somebody else's DID, so the SQL LIKE matches
    try await givenOtherConversation(
      peerName: Self.inviterPairwiseDID, peerDid: Self.malloryGroupDID)

    // When
    let result = await harness.repository.storeIncomingInvite(incomingInvite(inviterName: "Alice"))

    // Then the exact userId check rejects it
    _ = try groupSuccess(result)
    #expect(try await storedInvite() == nil)
  }

  @Test("should prefer the name we know an inviter by over the one in the invite body")
  func prefersTheNameWeKnowTheInviterBy() async throws {
    // Given a DIRECT chat where we call them "Bob from contacts"
    try await givenOtherConversation(peerName: "Bob from contacts")

    // When an invite arrives claiming a different name
    let result = await harness.repository.storeIncomingInvite(
      incomingInvite(inviterName: "Definitely Bob"))

    // Then
    _ = try groupSuccess(result)
    let stored = try #require(try await storedInvite())
    #expect(stored.inviterName == "Bob from contacts")
    #expect(stored.groupName == "Projekat")
  }

  @Test("should store a null group name when the invite carries none")
  func storesANullGroupName() async throws {
    // Given
    try await givenOtherConversation(peerName: "Bob")

    // When
    _ = await harness.repository.storeIncomingInvite(
      incomingInvite(inviterName: "Alice", groupName: ""))

    // Then the nullable v4 column stays null rather than holding an empty string
    let stored = try #require(try await storedInvite())
    #expect(stored.groupName == nil)
  }

  @Test("should drop an invite whose group DID is the inviter's pairwise DID")
  func dropsAnInviteNamingThePairwiseDidAsGroupDid() async throws {
    // Given a contact whose invite names their own pairwise DID as their group DID
    try await givenOtherConversation(peerName: "Bob")
    var invite = incomingInvite(inviterName: "Bob")
    invite.inviterGroupDid = Self.inviterPairwiseDID

    // When
    let result = await harness.repository.storeIncomingInvite(invite)

    // Then accepting it would file our 1:1 chat's traffic under the group, so it is not stored
    _ = try groupSuccess(result)
    #expect(try await storedInvite() == nil)
  }

  @Test("should drop an invite whose group DID another group already lists")
  func dropsAnInviteWhoseDidAnotherGroupLists() async throws {
    // Given
    try await givenOtherConversation(peerName: "Bob")
    try await harness.members.insertMember(
      member(Self.bobGroupDID, "Bobo", groupId: Self.otherGroupID))

    // When
    let result = await harness.repository.storeIncomingInvite(incomingInvite(inviterName: "Bob"))

    // Then
    _ = try groupSuccess(result)
    #expect(try await storedInvite() == nil)
  }

  @Test("should store an invite whose group DID only this group's conversation names")
  func storesAnInviteWhoseDidOnlyThisGroupNames() async throws {
    // Given the inviter is already a participant of this same group's conversation
    try await givenOtherConversation(peerName: "Bob")
    try await givenGroupConversation(
      participant(Self.bobGroupDID, "Bobo", isCurrentUser: false, joinedAt: 1_000))

    // When
    _ = await harness.repository.storeIncomingInvite(incomingInvite(inviterName: "Bob"))

    // Then the group's own conversation does not count as "elsewhere"
    #expect(try await storedInvite() != nil)
  }

  @Test("should drop an invite to a group we are in whose group DID another group already lists")
  func dropsAnInviteToOurGroupWhoseDidAnotherGroupLists() async throws {
    // Given we are already in the group, and the invite names a DID another group holds
    try await givenOtherConversation(peerName: "Bob")
    try await harness.members.insertMember(member(Self.ourGroupDID, "Alice", isSelf: true))
    try await harness.members.insertMember(
      member(Self.bobGroupDID, "Bobo", groupId: Self.otherGroupID))

    // When
    let result = await harness.repository.storeIncomingInvite(incomingInvite(inviterName: "Bob"))

    // Then it is not stored as accepted either, so its inviter never counts as in the group
    _ = try groupSuccess(result)
    #expect(try await storedInvite() == nil)
  }

  @Test(
    "should store an invite to a group we are in from an inviter the group does not list as accepted without sending anything"
  )
  func storesAnInviteFromAnUnlistedInviterAsAccepted() async throws {
    // Given we are already in the group, the inviter is a contact, and their group DID is not a
    // member the group lists
    try await givenOtherConversation(peerName: "Bob")
    try await harness.members.insertMember(member(Self.ourGroupDID, "Alice", isSelf: true))

    // When
    let result = await harness.repository.storeIncomingInvite(incomingInvite(inviterName: "Bob"))

    // Then
    _ = try groupSuccess(result)
    let stored = try #require(try await storedInvite())
    #expect(stored.status == "ACCEPTED")
    #expect(stored.inviterPairwiseDid == Self.inviterPairwiseDID)
    #expect(harness.navia.generated.isEmpty)
    #expect(harness.repositoryPacks.isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(try await memberDids() == [Self.ourGroupDID])
  }

  @Test("should read our membership and the inviter's in the transaction that stores the invite")
  func readsBothMembershipsInTheTransactionThatStoresTheInvite() async throws {
    // Given we are in the group, which is active, and the inviter is a contact
    try await givenOtherConversation(peerName: "Bob")
    try await givenOurGroup()
    let members = harness.members

    // When Bob joins as a member right before the transaction that stores his invite to us
    harness.transactions.beforeNext {
      try await members.insertMember(
        GroupMemberRecord(
          groupId: Self.groupID, groupDid: Self.bobGroupDID, displayName: "Bobo", addedAt: 1_000))
    }
    var addressed = incomingInvite(inviterName: "Bob")
    addressed.inviteePairwiseDid = Self.ourPairwiseDID
    _ = try groupSuccess(await harness.repository.storeIncomingInvite(addressed))

    // Then the transaction saw him as a member we know, and answered him from our group DID
    #expect(try await storedInvite()?.status == "ACCEPTED")
    #expect(
      harness.navia.packs.map { [$0.from, $0.to] } == [[Self.ourGroupDID, Self.bobGroupDID]])

    // When our own row goes right before the transaction that stores the next invite
    harness.transactions.beforeNext {
      try await members.deleteMemberByDid(groupId: Self.groupID, groupDid: Self.ourGroupDID)
    }
    var next = incomingInvite(inviterName: "Bob")
    next.nonce = "nonce-bb2"
    _ = try groupSuccess(await harness.repository.storeIncomingInvite(next))

    // Then the transaction saw that we are not in the group, and the invite waits for the user
    #expect(try await storedInvite(nonce: "nonce-bb2")?.status == "PENDING")
  }

  @Test(
    "should link and settle an accept from a member the group already lists without touching the member or queueing a roster"
  )
  func linksAnAcceptFromAListedMember() async throws {
    // Given our pending invite, and an accept from Bob's group DID, which the group lists, naming
    // the pairwise DID the invite went to
    try await givenOurGroup()
    try await givenOutgoingInvite()
    try await harness.members.insertMember(member(Self.bobGroupDID, "Bobo"))
    let before = try await harness.conversations.getConversationById(Self.groupID)

    // When
    let result = await harness.repository.markInviteAccepted(
      nonce: Self.nonce, accepterGroupDid: Self.bobGroupDID, accepterName: "Someone else",
      accepterPairwiseDid: Self.inviteePairwiseDID)

    // Then the invite is accepted and linked to his DID, and nothing else is written
    #expect(result.value == .alreadyMember)
    let invite = try await harness.invites.findInviteByNonce(Self.nonce)
    #expect(invite?.status == "ACCEPTED")
    #expect(invite?.accepterGroupDid == Self.bobGroupDID)
    #expect(try await insertedMemberDids().isEmpty)
    #expect(try await name(of: Self.bobGroupDID) == "Bobo")
    #expect(try await queued().isEmpty)
    #expect(try await harness.conversations.getConversationById(Self.groupID) == before)
  }

  @Test(
    "should count the inviter of an accepted invite as in the group only while their group DID is a current member"
  )
  func countsAnAcceptedInviterOnlyWhileTheirDidIsAMember() async throws {
    // Given Carol's accepted invite ties her to her group DID, which the group lists, and two more
    // accepted invites name nobody
    try await harness.members.insertMember(member(Self.ourGroupDID, "Alice", isSelf: true))
    try await harness.members.insertMember(member(Self.carolGroupDID, "Caty"))
    var accepted = incomingInviteRecord()
    accepted.status = "ACCEPTED"
    var blank = accepted
    blank.id = "blank"
    blank.nonce = "nonce-blank"
    blank.inviterPairwiseDid = ""
    var space = accepted
    space.id = "space"
    space.nonce = "nonce-space"
    space.inviterPairwiseDid = " "
    for invite in [accepted, blank, space] {
      try await harness.invites.insertIncomingInvite(invite)
    }

    // When
    let standing = try await harness.repository.getInviteStanding(groupId: Self.groupID)

    // Then
    #expect(standing.memberPairwiseDids == [Self.inviterPairwiseDID])
    #expect(standing.invitedPairwiseDids.isEmpty)
    #expect(standing.removedPairwiseDids.isEmpty)
  }

  // MARK: - Group DID collisions: accepting a stored invite

  @Test("should refuse to accept a stored invite whose group DID is the inviter's pairwise DID")
  func refusesAStoredInviteNamingThePairwiseDid() async throws {
    // Given an invite stored before the intake check existed
    var invite = incomingInviteRecord()
    invite.inviterGroupDid = Self.inviterPairwiseDID
    try await harness.invites.insertIncomingInvite(invite)

    // When
    let result = await harness.repository.acceptIncomingInvite(
      inviteId: Self.inviteRowID, ourDisplayName: "Alice")

    // Then nothing is minted, advertised, sent or written but the refusal itself
    _ = try groupFailure(result)
    try await expectNothingMintedOrSent()
    try await expectInviteRejected()
  }

  @Test("should refuse to accept a stored invite whose group DID another group already lists")
  func refusesAStoredInviteWhoseDidAnotherGroupLists() async throws {
    // Given
    try await harness.invites.insertIncomingInvite(incomingInviteRecord())
    try await harness.members.insertMember(
      member(Self.carolGroupDID, "Caty", groupId: Self.otherGroupID))

    // When
    let result = await harness.repository.acceptIncomingInvite(
      inviteId: Self.inviteRowID, ourDisplayName: "Alice")

    // Then
    _ = try groupFailure(result)
    try await expectNothingMintedOrSent()
    try await expectInviteRejected()
  }

  @Test("should refuse to accept a stored invite whose group DID a contact moved away from")
  func refusesAStoredInviteWhoseDidAContactMovedFrom() async throws {
    // Given
    try await harness.invites.insertIncomingInvite(incomingInviteRecord())
    try await givenContactMovedAway(from: Self.carolGroupDID)

    // When
    let result = await harness.repository.acceptIncomingInvite(
      inviteId: Self.inviteRowID, ourDisplayName: "Alice")

    // Then
    _ = try groupFailure(result)
    try await expectNothingMintedOrSent()
    try await expectInviteRejected()
  }

  // MARK: - Duplicate accept

  @Test("should treat a second invite for a group we are already in as already handled")
  func treatsASecondInviteAsAlreadyHandled() async throws {
    // Given Bob and Carol both invited us to the same group and we accepted Bob's, so the group
    // has its conversation and its history
    try await harness.invites.insertIncomingInvite(incomingInviteRecord())
    try await givenOurGroup()
    try await harness.messages.insertMessage(
      MessageRecord(
        id: "m-1", wireId: "m-1", conversationId: Self.groupID, senderId: Self.bobGroupDID,
        content: "hi",
        timestamp: 1_500, status: "READ", type: "TEXT"))
    let before = try await harness.conversations.getConversationById(Self.groupID)

    // When we accept Carol's invite too
    let result = await harness.repository.acceptIncomingInvite(
      inviteId: Self.inviteRowID, ourDisplayName: "Alice")

    // Then the group conversation is never inserted again: a REPLACE whose delete cascades to the
    // messages would wipe the group's entire history
    #expect(result.value == Self.groupID)
    #expect(try await harness.conversations.getConversationById(Self.groupID) == before)
    #expect(try await harness.messages.getMessageById("m-1") != nil)
    #expect(harness.navia.generated.isEmpty)
    #expect(try await harness.invites.getIncomingInviteById(Self.inviteRowID)?.status == "ACCEPTED")
  }

  // MARK: - Invitee lookup

  @Test(
    "should mark only a pending invite as invited, and leave a rejected, cancelled or unlinked one invitable"
  )
  func marksOnlyAPendingInviteAsInvited() async throws {
    // Given one pending, one accepted that linked no group DID, one rejected and one cancelled
    // invite
    try await harness.members.insertMember(member(Self.ourGroupDID, "Alice", isSelf: true))
    try await harness.invites.insertGroupInvites([
      outgoingInvite("i1", "did:key:zPendingPeer000000000", "PENDING"),
      outgoingInvite("i2", "did:key:zAcceptedPeer00000000", "ACCEPTED"),
      outgoingInvite("i3", "did:key:zRejectedPeer00000000", "REJECTED"),
      outgoingInvite("i4", "did:key:zCancelledPeer0000000", "CANCELLED"),
    ])

    // When
    let standing = try await harness.repository.getInviteStanding(groupId: Self.groupID)

    // Then only the pending one is marked; the rest can be asked again
    #expect(standing.invitedPairwiseDids == ["did:key:zPendingPeer000000000"])
    #expect(standing.memberPairwiseDids.isEmpty)
    #expect(standing.removedPairwiseDids.isEmpty)
  }

  // MARK: - Inbound routing lookup

  @Test("should resolve another member's group DID to its group")
  func resolvesAMembersDidToItsGroup() async throws {
    // Given exactly one row carries the DID, and it is somebody else's
    try await harness.members.insertMember(member(Self.bobGroupDID, "Bobo"))

    // When
    let groupId = try await harness.repository.findGroupIdByMemberDid(Self.bobGroupDID)

    // Then
    #expect(groupId == Self.groupID)
  }

  @Test("should resolve nothing when no member uses the DID")
  func resolvesNothingForAnUnusedDid() async throws {
    #expect(try await harness.repository.findGroupIdByMemberDid(Self.carolGroupDID) == nil)
  }

  @Test("should resolve nothing when members of two groups carry the DID")
  func resolvesNothingForADidOfTwoGroups() async throws {
    // Given a device that stored the same DID in two groups before writes were checked
    try await harness.members.insertMember(member(Self.bobGroupDID, "Bobo"))
    try await harness.members.insertMember(
      member(Self.bobGroupDID, "Bobo", groupId: Self.otherGroupID))

    // When
    let groupId = try await harness.repository.findGroupIdByMemberDid(Self.bobGroupDID)

    // Then routing fails closed rather than guess which group the frame is for
    #expect(groupId == nil)
  }

  @Test("should resolve nothing for our own group DID")
  func resolvesNothingForOurOwnDid() async throws {
    // Given the only row carrying the DID is our own membership row
    try await harness.members.insertMember(member(Self.ourGroupDID, "Alice", isSelf: true))

    // When a frame claims to come from our own group DID
    let groupId = try await harness.repository.findGroupIdByMemberDid(Self.ourGroupDID)

    // Then it is never filed as inbound or allowed to confirm our messages
    #expect(groupId == nil)
  }

  @Test("should resolve nothing when our own group DID is planted in another group")
  func resolvesNothingForOurDidPlantedElsewhere() async throws {
    // Given our self DID in one group, planted as a member row in another (the old lookup skipped
    // the self row and filed this DID under the other group)
    try await harness.members.insertMember(member(Self.ourGroupDID, "Alice", isSelf: true))
    try await harness.members.insertMember(
      member(Self.ourGroupDID, "Mallory", groupId: Self.otherGroupID))

    // When
    let groupId = try await harness.repository.findGroupIdByMemberDid(Self.ourGroupDID)

    // Then a frame claiming to come from us is never filed as inbound
    #expect(groupId == nil)
  }

  // MARK: - Helpers

  /// Our own row and Bob's as `senderGroupDid`, so a roster from him is authorised.
  func givenAuthorisedSender(_ senderGroupDid: String) async throws {
    try await harness.members.insertMember(member(Self.ourGroupDID, "Alice", isSelf: true))
    try await harness.members.insertMember(member(senderGroupDid, "Bobo"))
  }

  /// Bob is authorised and already known, and the group has its conversation; the newcomers a
  /// roster names are members of nothing yet.
  func givenAuthorisedRosterNamingNewcomers() async throws {
    try await givenAuthorisedSender(Self.bobGroupDID)
    try await givenGroupConversation()
  }

  func rosterFromBobNaming(_ dids: String...) async throws {
    let result = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: dids.map { GroupMember(name: "Newcomer", groupDid: $0) })
    _ = try groupSuccess(result)
  }

  /// How often the reads a roster's checks can make have run so far, counted on the test
  /// database: what Android verifies on its mocked DAOs.
  func reads() -> RosterCheckReads {
    let statements = harness.testDatabase.statements
    return RosterCheckReads(
      groupDidsOutside: statements.count(GroupMemberStore.groupDidsOutsideSQL),
      participantsOfOtherConversations: statements.count(
        ConversationStore.participantsOfOtherConversationsSQL),
      groupDidUsedOutside: statements.count(GroupMemberStore.groupDidUsedOutsideSQL),
      anyConversationCandidates: statements.count(ConversationStore.anyConversationCandidatesSQL))
  }

  /// The group's current members other than us and Bob, whom the givens insert.
  func insertedMemberDids() async throws -> Set<String> {
    try await memberDids().subtracting([Self.ourGroupDID, Self.bobGroupDID])
  }

  func memberDids() async throws -> Set<String> {
    try await harness.memberDids(Self.groupID)
  }

  /// The group conversation's participant DIDs, in order.
  func participantIds() async throws -> [String] {
    let record = try #require(try await harness.conversations.getConversationById(Self.groupID))
    return ConversationMapper.toDomainModel(record).participants.map(\.userId)
  }

  func name(of groupDid: String) async throws -> String? {
    try await harness.members.getMember(groupId: Self.groupID, groupDid: groupDid)?.displayName
  }

  func queued() async throws -> Set<String> {
    Set(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID))
  }

  /// Our own row and the group's conversation, the group an accept of our invite joins.
  func givenOurGroup() async throws {
    try await harness.members.insertMember(member(Self.ourGroupDID, "Alice", isSelf: true))
    try await givenGroupConversation()
  }

  /// The accept left the invite PENDING and unlinked, and wrote no member and no roster
  /// obligation.
  func expectNothingAccepted(
    accepter: String = Self.carolGroupDID, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let invite = try await harness.invites.findInviteByNonce(Self.nonce)
    #expect(invite?.status == "PENDING", sourceLocation: sourceLocation)
    #expect(invite?.accepterGroupDid == nil, sourceLocation: sourceLocation)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: accepter) == nil,
      sourceLocation: sourceLocation)
    #expect(try await queued().isEmpty, sourceLocation: sourceLocation)
  }

  /// Nothing was minted, advertised or sent, and the group got no member and no conversation.
  func expectNothingMintedOrSent(sourceLocation: SourceLocation = #_sourceLocation)
    async throws
  {
    #expect(harness.navia.generated.isEmpty, sourceLocation: sourceLocation)
    #expect(harness.advertises.isEmpty, sourceLocation: sourceLocation)
    #expect(harness.sentMessages.isEmpty, sourceLocation: sourceLocation)
    #expect(try await memberDids().isEmpty, sourceLocation: sourceLocation)
    #expect(
      try await harness.conversations.getConversationById(Self.groupID) == nil,
      sourceLocation: sourceLocation)
  }

  /// The refused invite leaves the pending list: retrying it would fail the same way.
  func expectInviteRejected(sourceLocation: SourceLocation = #_sourceLocation)
    async throws
  {
    #expect(
      try await harness.invites.getIncomingInviteById(Self.inviteRowID)?.status == "REJECTED",
      sourceLocation: sourceLocation)
  }

  /// A DIRECT conversation other than this group's, with `peerDid` named `peerName`.
  func givenOtherConversation(
    peerName: String, peerDid: String = Self.inviterPairwiseDID
  ) async throws {
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-1", ourDid: Self.ourPairwiseDID, peerDid: peerDid, peerName: peerName,
        ourName: "Me"))
  }

  /// A contact whose chat moved to another DID, away from `formerDid`.
  func givenContactMovedAway(from formerDid: String) async throws {
    var contact = participant("did:peer:2.EzMovedContact", "Caty", isCurrentUser: false)
    contact.formerDid = formerDid
    try await harness.conversations.insertConversation(
      conversationRecord(
        id: "direct-moved",
        participants: [participant("did:peer:2.EzOurOther", "", isCurrentUser: true), contact]))
  }

  /// The group's conversation: us as its ADMIN, then `others`.
  func givenGroupConversation(_ others: Participant...) async throws {
    try await harness.conversations.insertConversation(
      ConversationMapper.toEntity(
        Conversation(
          id: Self.groupID, name: "Projekat",
          participants: [
            participant(
              Self.ourGroupDID, "Alice", isCurrentUser: true, role: .admin, joinedAt: 1_000)
          ] + others, lastMessage: nil, unreadCount: 0, isPinned: false,
          createdAt: 0, updatedAt: 0, type: .group, status: .active, avatarUrl: nil)))
  }

  func givenOutgoingInvite() async throws {
    try await harness.invites.insertGroupInvite(
      GroupInviteRecord(
        id: "outgoing-1", groupId: Self.groupID, inviteePairwiseDid: Self.inviteePairwiseDID,
        inviterGroupDid: Self.ourGroupDID, nonce: Self.nonce, contactName: "Invitee",
        createdAt: 1_000, status: "PENDING"))
  }

  func accept(_ accepterGroupDid: String, _ name: String) async
    -> AppResult<GroupInviteAcceptOutcome>
  {
    await harness.repository.markInviteAccepted(
      nonce: Self.nonce, accepterGroupDid: accepterGroupDid, accepterName: name)
  }

  func storedInvite(nonce: String = "nonce-bb1") async throws
    -> IncomingGroupInviteRecord?
  {
    try await harness.invites.findIncomingInvite(nonce: nonce, groupId: Self.groupID)
  }

  func incomingInvite(inviterName: String, groupName: String = "Projekat")
    -> IncomingGroupInvite
  {
    IncomingGroupInvite(
      groupId: Self.groupID, inviterGroupDid: Self.bobGroupDID,
      inviterPairwiseDid: Self.inviterPairwiseDID, inviterName: inviterName, nonce: "nonce-bb1",
      receivedAt: 1_000, groupName: groupName, bundle: testInviterBundle)
  }

  func incomingInviteRecord() -> IncomingGroupInviteRecord {
    IncomingGroupInviteRecord(
      id: Self.inviteRowID, groupId: Self.groupID, inviterGroupDid: Self.carolGroupDID,
      inviterPairwiseDid: Self.inviterPairwiseDID, inviterName: "Caty", groupName: "Projekat",
      nonce: "nonce-cc1", receivedAt: 2_000, status: "PENDING", rk: testInviterRk)
  }

  func outgoingInvite(_ id: String, _ inviteePairwiseDid: String, _ status: String)
    -> GroupInviteRecord
  {
    GroupInviteRecord(
      id: id, groupId: Self.groupID, inviteePairwiseDid: inviteePairwiseDid,
      inviterGroupDid: Self.ourGroupDID, nonce: "nonce-\(id)", contactName: "Peer \(id)",
      createdAt: 1_000, status: status)
  }

  func member(
    _ did: String, _ name: String, isSelf: Bool = false, groupId: String = Self.groupID
  ) -> GroupMemberRecord {
    GroupMemberRecord(
      groupId: groupId, groupDid: did, displayName: name, isSelf: isSelf, addedAt: 1_000)
  }
}
