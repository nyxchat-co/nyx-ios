import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// Inviting back a member whose membership ended (`docs/protocols/groups.md`), through the
/// real inbound group handler against a real database. Ported from nyx-android's
/// `GroupRepositoryImplReinviteTest`.
///
/// We are Carol. We joined G1 through Bob, who created it and so reads as in the group, and Bob's
/// roster told us about David, whom we then invited ourselves; David's device answered from the
/// group DID it already holds, so our invite is linked to that DID. The add-members picker marks
/// David as in the group only while that DID is a current member, and as invited only while an
/// invite of ours to him is PENDING. Once he left, he can be invited again, and his accept from a
/// new group DID links the new invite. Once the creator removed him, only the creator may invite
/// him back: our own device refuses to send the invite, or to let in an accept of one sent before
/// the removal. Once the creator removed us, our device takes an invite back only from the creator.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplReinviteTests {
  static let g1 = "group-uuid-1"
  static let ourPairwiseDid = "did:key:zOurPairwise000000000"
  static let bobPairwiseDid = "did:key:zBobPairwise000000000"
  static let davidPairwiseDid = "did:key:zDavidPairwise00000000"
  static let ourG1Did = "did:key:zOurGroupDidG10000000"
  static let bobG1Did = "did:key:zBobGroupDidG10000000"
  static let davidG1Did = "did:key:zDavidGroupDidG1000000"

  // The group DID David's device mints when it joins G1 again
  static let davidG1NewDid = "did:key:zDavidGroupDidG1Again0"

  // The group DID our device mints when it joins G1 again
  static let ourG1NewDid = "did:key:zOurGroupDidG1Again000"

  let harness: GroupHarness

  init() async throws {
    harness = try GroupHarness()
    harness.navia.mint(Self.ourG1Did)
    harness.navia.answerPacks { _ in "packed-control" }
    // Bob and David are contacts: the pairwise chats invites travel over
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-bob", ourDid: Self.ourPairwiseDid, peerDid: Self.bobPairwiseDid, peerName: "Bob",
        ourName: "Carol"))
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-david", ourDid: Self.ourPairwiseDid, peerDid: Self.davidPairwiseDid,
        peerName: "David", ourName: "Carol"))
  }

  // MARK: - A member who left

  @Test(
    "should offer a member who left for a fresh invite, and link the accept from the new group DID he rejoins under"
  )
  func offersAMemberWhoLeftForAFreshInvite() async throws {
    // Given David is in the group, tied to his group DID by his answer to our invite
    try await joinG1ThroughBob()
    try await inviteDavidAndHearBack(from: Self.davidG1Did)
    #expect(
      try await standing()
        == GroupInviteStanding(memberPairwiseDids: [Self.bobPairwiseDid, Self.davidPairwiseDid]))

    // When David leaves
    #expect(try await harness.handle(leaveFrame(from: Self.davidG1Did)))

    // Then nothing marks him: not in the group, not invited, not removed
    #expect(try await standing() == GroupInviteStanding(memberPairwiseDids: [Self.bobPairwiseDid]))

    // When we invite him again
    harness.clearCalls()
    _ = try groupSuccess(
      await harness.repository.sendGroupInvite(
        groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David"))

    // Then a new invite with a new nonce goes out, and he reads as invited
    let invites = try await outgoingInvites(Self.davidPairwiseDid)
    #expect(invites.count == 2)
    let fresh = try #require(invites.first { $0.status == "PENDING" })
    #expect(fresh.nonce != invites.first { $0.status == "ACCEPTED" }?.nonce)
    #expect(harness.repositoryPacks.count == 1)
    #expect(
      try await standing()
        == GroupInviteStanding(
          memberPairwiseDids: [Self.bobPairwiseDid], invitedPairwiseDids: [Self.davidPairwiseDid]))

    // When his device accepts it from the group DID it mints to join again
    #expect(
      try await harness.handle(
        acceptFrame(from: Self.davidG1NewDid, nonce: fresh.nonce, invitee: Self.davidPairwiseDid)))

    // Then he is a member again under the new DID, the new invite is linked to it, and the picker
    // marks him as in the group
    let rejoined = try await harness.members.getMember(
      groupId: Self.g1, groupDid: Self.davidG1NewDid)
    #expect(rejoined != nil)
    #expect(rejoined?.leftAt == nil)
    #expect(
      try await harness.invites.findInviteByNonce(fresh.nonce)?.accepterGroupDid
        == Self.davidG1NewDid)
    #expect(
      try await standing()
        == GroupInviteStanding(memberPairwiseDids: [Self.bobPairwiseDid, Self.davidPairwiseDid]))
  }

  // MARK: - A member the creator removed

  @Test("should refuse to invite back a member the creator removed when we are not the creator")
  func refusesToInviteBackARemovedMember() async throws {
    // Given David was in the group, tied to his group DID, and Bob, the creator, removed him
    try await joinG1ThroughBob()
    try await inviteDavidAndHearBack(from: Self.davidG1Did)
    #expect(try await harness.handle(removeFrame(from: Self.bobG1Did, did: Self.davidG1Did)))
    #expect(
      try await harness.members.getMember(groupId: Self.g1, groupDid: Self.davidG1Did)?.leftReason
        == "REMOVED")

    // Then the picker marks him as one only the creator may invite back
    #expect(
      try await standing()
        == GroupInviteStanding(
          memberPairwiseDids: [Self.bobPairwiseDid], removedPairwiseDids: [Self.davidPairwiseDid]))

    // When we try anyway
    harness.clearCalls()
    let result = await harness.repository.sendGroupInvite(
      groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David")

    // Then nothing is stored or sent
    _ = try groupFailure(result)
    #expect(try await outgoingInvites(Self.davidPairwiseDid).map(\.status) == ["ACCEPTED"])
    #expect(harness.repositoryPacks.isEmpty)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("should let the creator invite back a member they removed")
  func letsTheCreatorInviteBack() async throws {
    // Given we created G1, and removed David, whose accept had tied him to his group DID
    try await givenOurOwnGroupWithRemovedDavid()

    // Then the picker does not mark him
    #expect(try await standing() == GroupInviteStanding())

    // When we invite him again
    let result = await harness.repository.sendGroupInvite(
      groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David")

    // Then the invite goes out, and he reads as invited
    _ = try groupSuccess(result)
    #expect(harness.repositoryPacks.count == 1)
    #expect(
      try await standing() == GroupInviteStanding(invitedPairwiseDids: [Self.davidPairwiseDid]))

    // When his device accepts it from the group DID it mints to join again
    let fresh = try #require(
      try await outgoingInvites(Self.davidPairwiseDid).first { $0.status == "PENDING" })
    #expect(
      try await harness.handle(
        acceptFrame(from: Self.davidG1NewDid, nonce: fresh.nonce, invitee: Self.davidPairwiseDid)))

    // Then he is a member again under the new DID
    let rejoined = try await harness.members.getMember(
      groupId: Self.g1, groupDid: Self.davidG1NewDid)
    #expect(rejoined != nil)
    #expect(rejoined?.leftAt == nil)
    #expect(try await harness.invites.findInviteByNonce(fresh.nonce)?.status == "ACCEPTED")
  }

  @Test("should refuse an accept of our pending invite from a contact the creator removed since")
  func refusesAnAcceptFromAContactRemovedSince() async throws {
    // Given we joined G1 through Bob, the creator, Bob's roster named David, and our invite to
    // David is still PENDING
    try await joinG1ThroughBob()
    _ = try groupSuccess(
      await harness.repository.sendGroupInvite(
        groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David"))
    let ours = try await outgoingInvites(Self.davidPairwiseDid)
    try #require(ours.count == 1)
    let nonce = ours[0].nonce

    // And David's own invite to us, answered from the group DID we hold, tied him to his group
    // DID, which Bob then removed
    #expect(
      try await harness.handle(
        inviteFrame(
          nonce: "nonce-david-1", from: Self.davidPairwiseDid, groupDid: Self.davidG1Did,
          invitee: Self.ourPairwiseDid)))
    #expect(
      try await harness.invites.findIncomingInvite(nonce: "nonce-david-1", groupId: Self.g1)?
        .status == "ACCEPTED")
    #expect(try await harness.handle(removeFrame(from: Self.bobG1Did, did: Self.davidG1Did)))
    #expect(
      try await harness.members.getMember(groupId: Self.g1, groupDid: Self.davidG1Did)?.leftReason
        == "REMOVED")

    // When his device, which does not refuse our invite, accepts it from a new group DID
    harness.clearCalls()
    #expect(
      try await harness.handle(
        acceptFrame(from: Self.davidG1NewDid, nonce: nonce, invitee: Self.davidPairwiseDid)))

    // Then he is not let back in: no member row, nothing linked, no roster queued or sent, and
    // the one frame tells him alone that we did not take him in
    #expect(
      try await harness.members.getMember(groupId: Self.g1, groupDid: Self.davidG1NewDid) == nil)
    #expect(try await harness.invites.findInviteByNonce(nonce)?.accepterGroupDid == nil)
    #expect(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.g1).isEmpty)
    #expect(harness.navia.packs.map(\.to) == [Self.davidG1NewDid])
    let type = try packedJSON(harness.navia.packs.first?.message ?? "{}").optString("type")
    #expect(type == DIDCommType.groupRefused.rawValue)

    // And the invite is settled as rejected, so the picker marks him as one only the creator may
    // invite back
    #expect(try await harness.invites.findInviteByNonce(nonce)?.status == "REJECTED")
    #expect(
      try await standing()
        == GroupInviteStanding(
          memberPairwiseDids: [Self.bobPairwiseDid], removedPairwiseDids: [Self.davidPairwiseDid]))
  }

  // MARK: - Us, removed by the creator

  @Test(
    "should refuse to rejoin, through a non-creator's invite, a group the creator removed us from")
  func refusesToRejoinThroughANonCreatorsInvite() async throws {
    // Given David's invite to G1 arrived before we joined and is still PENDING; we then joined
    // through Bob, the creator, and Bob removed us
    #expect(
      try await harness.handle(
        inviteFrame(
          nonce: "nonce-david-early", from: Self.davidPairwiseDid, groupDid: Self.davidG1Did)))
    try await joinG1ThroughBob()
    #expect(try await harness.handle(removeFrame(from: Self.bobG1Did, did: Self.ourG1Did)))
    #expect(try await harness.conversations.getConversationById(Self.g1)?.status == "CLOSED")
    harness.clearCalls()

    // When David, who is not the creator, invites us again, naming Bob as the creator, and so does
    // an inviter who names no creator at all
    #expect(
      try await harness.handle(
        inviteFrame(
          nonce: "nonce-david-late", from: Self.davidPairwiseDid, groupDid: Self.davidG1Did)))
    #expect(
      try await harness.handle(
        inviteFrame(
          nonce: "nonce-david-older", from: Self.davidPairwiseDid, groupDid: Self.davidG1Did,
          adminDid: .some(nil))))

    // Then both are stored as rejected, and only the invite from before the removal is offered
    #expect(
      try await harness.invites.findIncomingInvite(nonce: "nonce-david-late", groupId: Self.g1)?
        .status == "REJECTED")
    #expect(
      try await harness.invites.findIncomingInvite(nonce: "nonce-david-older", groupId: Self.g1)?
        .status == "REJECTED")
    #expect(
      try await first(harness.repository.getPendingIncomingInvites())?.map(\.nonce)
        == ["nonce-david-early"])

    // When the user accepts that one
    let early = try #require(
      try await harness.invites.findIncomingInvite(nonce: "nonce-david-early", groupId: Self.g1))
    let result = await harness.repository.acceptIncomingInvite(
      inviteId: early.id, ourDisplayName: "Carol")

    // Then it is refused before a group DID is minted, and not offered again
    _ = try groupFailure(result)
    #expect(
      try await harness.invites.findIncomingInvite(nonce: "nonce-david-early", groupId: Self.g1)?
        .status == "REJECTED")
    #expect(try await first(harness.repository.getPendingIncomingInvites())?.isEmpty == true)
    #expect(harness.navia.generated.isEmpty)
    #expect(harness.advertises.isEmpty)
    #expect(harness.repositoryPacks.isEmpty)
    #expect(harness.sentMessages.isEmpty)

    // And the group stays closed, with no member row of ours
    #expect(try await harness.conversations.getConversationById(Self.g1)?.status == "CLOSED")
    #expect(try await harness.members.getSelfMember(groupId: Self.g1) == nil)
  }

  @Test("should rejoin a group the creator removed us from through the creator's own invite")
  func rejoinsThroughTheCreatorsOwnInvite() async throws {
    // Given we joined G1 through Bob, the creator, and Bob removed us
    try await joinG1ThroughBob()
    #expect(try await harness.handle(removeFrame(from: Self.bobG1Did, did: Self.ourG1Did)))
    harness.navia.mint(Self.ourG1NewDid)

    // When Bob invites us again
    #expect(try await harness.handle(inviteFrame(nonce: "nonce-bob-2")))

    // Then it is offered, and accepting it opens the group again under a new group DID
    let stored = try #require(
      try await harness.invites.findIncomingInvite(nonce: "nonce-bob-2", groupId: Self.g1))
    #expect(stored.status == "PENDING")
    let joined = await harness.repository.acceptIncomingInvite(
      inviteId: stored.id, ourDisplayName: "Carol")
    #expect(joined.value == Self.g1)
    #expect(try await harness.members.getOurGroupDid(groupId: Self.g1) == Self.ourG1NewDid)
    #expect(try await harness.conversations.getConversationById(Self.g1)?.status == "ACTIVE")
  }

  @Test(
    "should let anybody invite us again once our own leave ended the membership the creator gave back"
  )
  func letsAnybodyInviteUsAfterOurOwnLeave() async throws {
    // Given Bob removed us from G1, invited us back, and we then left it ourselves
    try await harness.conversations.insertConversation(closedG1())
    _ = try await harness.endedMemberships.record(
      EndedGroupMembershipRecord(
        ourGroupDid: Self.ourG1Did, groupId: Self.g1, reason: "REMOVED", endedAt: 1_000))
    _ = try await harness.endedMemberships.record(
      EndedGroupMembershipRecord(
        ourGroupDid: Self.ourG1NewDid, groupId: Self.g1, reason: "LEFT", endedAt: 2_000))

    // When David, who is not the creator, invites us
    #expect(
      try await harness.handle(
        inviteFrame(nonce: "nonce-david-1", from: Self.davidPairwiseDid, groupDid: Self.davidG1Did)
      ))

    // Then the invite is offered
    #expect(
      try await harness.invites.findIncomingInvite(nonce: "nonce-david-1", groupId: Self.g1)?
        .status == "PENDING")
    #expect(
      try await first(harness.repository.getPendingIncomingInvites())?.map(\.nonce)
        == ["nonce-david-1"])
  }

  // MARK: - Helpers

  private func standing() async throws -> GroupInviteStanding {
    try await harness.repository.getInviteStanding(groupId: Self.g1)
  }

  /// Bob's invite to G1, naming him as the creator, arrives and the user accepts it, as "Carol";
  /// Bob's roster then names David.
  private func joinG1ThroughBob() async throws {
    try #require(try await harness.handle(inviteFrame(nonce: "nonce-bob-1")))
    let stored = try #require(
      try await harness.invites.findIncomingInvite(nonce: "nonce-bob-1", groupId: Self.g1),
      "Bob's invite to G1 is stored")
    let joined = await harness.repository.acceptIncomingInvite(
      inviteId: stored.id, ourDisplayName: "Carol")
    try #require(joined.value == Self.g1)
    #expect(try await harness.members.getAdminDid(groupId: Self.g1) == Self.bobG1Did)
    try #require(
      try await harness.handle(
        rosterFrame([("Bob", Self.bobG1Did), ("Carol", Self.ourG1Did), ("David", Self.davidG1Did)])
      ))
  }

  /// Our invite to David, answered from `groupDid` and naming his pairwise DID, which links it.
  private func inviteDavidAndHearBack(from groupDid: String) async throws {
    _ = try groupSuccess(
      await harness.repository.sendGroupInvite(
        groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David"))
    let invites = try await outgoingInvites(Self.davidPairwiseDid)
    try #require(invites.count == 1)
    let nonce = invites[0].nonce
    #expect(
      try await harness.handle(
        acceptFrame(from: groupDid, nonce: nonce, invitee: Self.davidPairwiseDid)))
    #expect(try await harness.invites.findInviteByNonce(nonce)?.accepterGroupDid == groupDid)
  }

  /// G1 as its creator holds it after removing David: our row as creator, his tombstone, our
  /// accepted invite tied to it.
  private func givenOurOwnGroupWithRemovedDavid() async throws {
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g1, groupDid: Self.ourG1Did, displayName: "Carol", isSelf: true,
        addedAt: 1_000, adminDid: Self.ourG1Did))
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g1, groupDid: Self.davidG1Did, displayName: "David", addedAt: 2_000,
        addedByDid: Self.ourG1Did, leftAt: 3_000, leftReason: "REMOVED"))
    try await harness.invites.insertGroupInvite(
      GroupInviteRecord(
        id: "invite-david-1", groupId: Self.g1, inviteePairwiseDid: Self.davidPairwiseDid,
        inviterGroupDid: Self.ourG1Did, nonce: "nonce-david-1", contactName: "David",
        createdAt: 1_500, status: "ACCEPTED", accepterGroupDid: Self.davidG1Did))
    try await harness.conversations.insertConversation(
      ConversationMapper.toEntity(
        Conversation(
          id: Self.g1, name: "Projekat",
          participants: [
            participant(Self.ourG1Did, "Carol", isCurrentUser: true, role: .admin, joinedAt: 1_000)
          ], lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 1_000,
          updatedAt: 3_000, type: .group, status: .active, avatarUrl: nil)))
  }

  /// G1's conversation as a group we no longer hold a member row in leaves it: CLOSED.
  private func closedG1() -> ConversationRecord {
    ConversationMapper.toEntity(
      Conversation(
        id: Self.g1, name: "Projekat",
        participants: [
          participant(Self.ourG1NewDid, "Carol", isCurrentUser: true, joinedAt: 1_000)
        ],
        lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 1_000,
        updatedAt: 2_000, type: .group, status: .closed, avatarUrl: nil))
  }

  private func outgoingInvites(_ pairwiseDid: String) async throws -> [GroupInviteRecord] {
    try await harness.invites.getAllInvitesForGroup(groupId: Self.g1)
      .filter { $0.inviteePairwiseDid == pairwiseDid }
  }

  /// An invite to G1 from `from`, whose group DID there is `groupDid`, naming `adminDid` as the
  /// creator (`.some(nil)` names none) and, when given, `invitee` as whom it is for.
  private func inviteFrame(
    nonce: String, from: String = Self.bobPairwiseDid, groupDid: String = Self.bobG1Did,
    adminDid: String?? = nil, invitee: String? = nil
  ) -> String {
    var body = jsonObject([
      "group_id": Self.g1, "did": groupDid, "nonce": nonce, "group_name": "Projekat",
      "inviter_name": from == Self.bobPairwiseDid ? "Bob" : "David",
    ])
    if let adminDid = adminDid ?? Self.bobG1Did { body.put("admin_did", adminDid) }
    if let invitee { body.put("invitee", invitee) }
    return groupFrame(
      .groupInvite, id: "invite-\(nonce)", from: from, to: [Self.ourPairwiseDid], body: body)
  }

  private func rosterFrame(_ members: [(name: String, did: String)]) -> String {
    var body = jsonObject(["group_id": Self.g1])
    body.put("members", rosterMembers(members))
    return groupFrame(
      .groupMembers, id: "roster-1", from: Self.bobG1Did, to: [Self.ourG1Did], body: body)
  }

  private func acceptFrame(from: String, nonce: String, invitee: String) -> String {
    groupFrame(
      .groupInviteAccept, id: "accept-\(from)-\(nonce)", from: from, to: [Self.ourG1Did],
      body: jsonObject(["group_id": Self.g1, "nonce": nonce, "name": "David", "invitee": invitee]))
  }

  private func leaveFrame(from: String) -> String {
    groupFrame(
      .groupLeave, id: "leave-\(from)", from: from, to: [Self.ourG1Did],
      body: jsonObject(["group_id": Self.g1]))
  }

  private func removeFrame(from: String, did: String) -> String {
    groupFrame(
      .groupRemove, id: "remove-\(did)", from: from, to: [Self.ourG1Did],
      body: jsonObject(["group_id": Self.g1, "did": did]))
  }
}
