import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// Who the member picker knows to be in a group besides the people we invited ourselves: the
/// contacts whose invite to it we accepted, while the group DID they invited us from is a current
/// member, replayed against a real database. Ported from nyx-android's
/// `GroupRepositoryImplInviterTest`.
///
/// Two people can invite the same person to one group (Bob and Carol both invite David). The
/// invite that arrives once we are in the group is stored as ACCEPTED straight away: no modal and
/// no new group DID. Its inviter then counts as a member for the picker once the group lists their
/// group DID, just like the one we joined through. Here the inviter's group DID is not a member the
/// group lists, so they do not count yet, and nothing goes back to them either;
/// `GroupRepositoryImplDuplicateInviteTests` covers the answer a member we know gets
/// (`docs/protocols/groups.md`, "Creating and joining").
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplInviterTests {
  static let g1 = "group-uuid-1"
  static let g2 = "group-uuid-2"
  static let ourPairwiseDid = "did:key:zOurPairwise000000000"
  static let bobPairwiseDid = "did:key:zBobPairwise000000000"
  static let carolPairwiseDid = "did:key:zCarolPairwise00000000"
  static let danPairwiseDid = "did:key:zDanPairwise000000000"
  static let erinPairwiseDid = "did:key:zErinPairwise00000000"
  static let ourG1Did = "did:key:zOurGroupDidG10000000"
  static let bobG1Did = "did:key:zBobGroupDidG10000000"
  static let bobG2Did = "did:key:zBobGroupDidG20000000"
  static let carolG1Did = "did:key:zCarolGroupDidG1000000"
  static let danG1Did = "did:key:zDanGroupDidG10000000"

  let harness: GroupHarness

  init() async throws {
    harness = try GroupHarness()
    harness.navia.mint(Self.ourG1Did)
    // Bob and Carol are contacts: the pairwise chats their invites travel over
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-bob", ourDid: Self.ourPairwiseDid, peerDid: Self.bobPairwiseDid, peerName: "Bob"))
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-carol", ourDid: Self.ourPairwiseDid, peerDid: Self.carolPairwiseDid,
        peerName: "Carol"))
  }

  // MARK: - The inviter set

  @Test("should list the contact whose invite we joined the group through")
  func listsTheContactWeJoinedThrough() async throws {
    // Given we joined G1 by accepting Bob's invite
    try await joinThroughBob()

    // When
    let inviters = try await harness.repository.getInviteStanding(groupId: Self.g1)
      .memberPairwiseDids

    // Then
    #expect(inviters == [Self.bobPairwiseDid])
  }

  @Test("should leave out pending, rejected, blank and other groups' inviters")
  func leavesOutOtherInviters() async throws {
    // Given G1 has one accepted invite next to a pending, a rejected and a blank one, and Erin's
    // accepted invite is for another group; every inviter's group DID is a current member
    try await harness.invites.insertIncomingInvite(
      storedInvite("i1", Self.g1, Self.bobPairwiseDid, "ACCEPTED"))
    try await harness.invites.insertIncomingInvite(
      storedInvite("i2", Self.g1, Self.carolPairwiseDid, "PENDING"))
    try await harness.invites.insertIncomingInvite(
      storedInvite("i3", Self.g1, Self.danPairwiseDid, "REJECTED"))
    try await harness.invites.insertIncomingInvite(storedInvite("i4", Self.g1, "", "ACCEPTED"))
    try await harness.invites.insertIncomingInvite(
      storedInvite("i5", Self.g2, Self.erinPairwiseDid, "ACCEPTED"))
    for id in ["i1", "i2", "i3", "i4"] {
      try await harness.members.insertMember(
        currentMember(Self.g1, "did:key:zInviterGroupDid-\(id)"))
    }
    try await harness.members.insertMember(currentMember(Self.g2, "did:key:zInviterGroupDid-i5"))

    // When
    let inviters = try await harness.repository.getInviteStanding(groupId: Self.g1)
      .memberPairwiseDids

    // Then only the accepted invite to G1 names someone we know is in it
    #expect(inviters == [Self.bobPairwiseDid])
  }

  @Test("should list nobody for a group we joined through no invite")
  func listsNobodyWithoutAnInvite() async throws {
    // Given / When
    let inviters = try await harness.repository.getInviteStanding(groupId: Self.g1)
      .memberPairwiseDids

    // Then
    #expect(inviters.isEmpty)
  }

  @Test("should name the invite a linked device asks for, a waiting one first")
  func namesTheInviteALinkedDeviceAsksFor() async throws {
    func row(_ id: String, _ status: String, at: Int64, from: String = "did:inviter")
      -> IncomingGroupInviteRecord
    {
      IncomingGroupInviteRecord(
        id: id, groupId: Self.g1, inviterGroupDid: from,
        inviterPairwiseDid: Self.bobPairwiseDid, inviterName: "Bob", nonce: "nonce-\(id)",
        receivedAt: at, status: status, rk: testInviterRk)
    }
    func named(_ inviter: String = "did:inviter") async throws -> NamedInvite {
      try await harness.repository.incomingInvite(groupId: Self.g1, inviterGroupDid: inviter)
    }
    try await harness.invites.insertIncomingInvite(row("waiting", "PENDING", at: 1_000))
    try await harness.invites.insertIncomingInvite(row("later", "ACCEPTED", at: 2_000))
    try await harness.invites.insertIncomingInvite(
      row("other", "PENDING", at: 3_000, from: "did:other"))
    #expect(try await named() == .invite("waiting"))

    try await harness.invites.insertIncomingInvite(row("waiting", "REJECTED", at: 1_000))
    #expect(try await named() == .invite("later"))

    #expect(try await named("did:nobody") == .unknown)
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g1, groupDid: Self.ourG1Did, displayName: "Me", isSelf: true,
        addedAt: 2_000))
    #expect(try await named("did:nobody") == .member)
  }

  // MARK: - An invite to a group we are already in

  @Test(
    "should store an invite to a group we are already in from an inviter the group does not list as accepted, without the modal or a frame"
  )
  func storesAnInviteFromAnUnlistedInviterAsAccepted() async throws {
    // Given we are in G1 through Bob, and no roster has told us about Carol
    try await joinThroughBob()
    harness.clearCalls()

    // When Carol invites us to G1 too
    let result = await harness.repository.storeIncomingInvite(
      invite(Self.g1, Self.carolG1Did, Self.carolPairwiseDid, "Carol", nonce: "nonce-carol"))

    // Then her invite is stored as accepted and never reaches the pending flow behind the modal
    _ = try groupSuccess(result)
    let stored = try #require(
      try await harness.invites.findIncomingInvite(nonce: "nonce-carol", groupId: Self.g1))
    #expect(stored.status == "ACCEPTED")
    #expect(try await harness.invites.getPendingIncomingInvitesSnapshot().isEmpty)

    // And nothing is minted, advertised, packed or sent
    #expect(harness.navia.generated.isEmpty)
    #expect(harness.advertises.isEmpty)
    #expect(harness.repositoryPacks.isEmpty)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)

    // And the group itself is untouched
    #expect(try await harness.memberDids(Self.g1) == [Self.ourG1Did, Self.bobG1Did])

    // And Carol does not count as in the group until a roster lists the group DID she invited us
    // from
    #expect(
      try await harness.repository.getInviteStanding(groupId: Self.g1).memberPairwiseDids
        == [Self.bobPairwiseDid])
    try await harness.members.insertMember(currentMember(Self.g1, Self.carolG1Did))
    #expect(
      try await harness.repository.getInviteStanding(groupId: Self.g1).memberPairwiseDids
        == [Self.bobPairwiseDid, Self.carolPairwiseDid])
  }

  @Test("should drop an invite to a group we are already in from a sender we have no chat with")
  func dropsAnInviteFromAStranger() async throws {
    // Given we are in G1 through Bob, and Dan has no DIRECT conversation with us
    try await joinThroughBob()

    // When Dan invites us to G1 under a group DID nobody holds
    let result = await harness.repository.storeIncomingInvite(
      invite(Self.g1, Self.danG1Did, Self.danPairwiseDid, "Dan", nonce: "nonce-dan"))

    // Then the stranger check drops it before the already-in-the-group branch can store it
    _ = try groupSuccess(result)
    #expect(
      try await harness.invites.findIncomingInvite(nonce: "nonce-dan", groupId: Self.g1) == nil)

    // And Dan does not count as in the group
    #expect(
      try await harness.repository.getInviteStanding(groupId: Self.g1).memberPairwiseDids
        == [Self.bobPairwiseDid])
  }

  @Test("should keep an invite to a group we are not in pending")
  func keepsAnInviteToAnotherGroupPending() async throws {
    // Given we are in G1 through Bob
    try await joinThroughBob()

    // When Bob invites us to G2
    _ = await harness.repository.storeIncomingInvite(
      invite(Self.g2, Self.bobG2Did, Self.bobPairwiseDid, "Bob", nonce: "nonce-g2"))

    // Then it waits for the user in the modal, and Bob is not counted in G2 yet
    let pending = try await harness.invites.getPendingIncomingInvitesSnapshot()
    #expect(pending.map(\.nonce) == ["nonce-g2"])
    #expect(
      try await harness.repository.getInviteStanding(groupId: Self.g2).memberPairwiseDids.isEmpty)
  }

  @Test("should show a re-sent invite again after an ignore and keep one row while it waits")
  func reshowsAResentInvite() async throws {
    // Given Bob's invite to G2 reached us once
    let first = invite(Self.g2, Self.bobG2Did, Self.bobPairwiseDid, "Bob", nonce: "nonce-g2")
    _ = await harness.repository.storeIncomingInvite(first)
    let storedId = try #require(
      try await harness.invites.findIncomingInvite(nonce: "nonce-g2", groupId: Self.g2)?.id)

    for status in ["PENDING", "REJECTED"] {
      // When it still waits, or the user ignored it, and Bob sends the same invite again
      try await harness.invites.updateIncomingInviteStatus(inviteId: storedId, status: status)
      _ = await harness.repository.storeIncomingInvite(first)

      // Then it waits in the modal as one row
      let pending = try await harness.invites.getPendingIncomingInvitesSnapshot()
      #expect(pending.map(\.id) == [storedId])
    }
  }

  @Test("should take an ignored invite back once and drop a resend after it was ignored again")
  func revivesAnIgnoredInviteOnce() async throws {
    // Given Bob's invite to G2 reached us and the user ignored it
    var resent = invite(Self.g2, Self.bobG2Did, Self.bobPairwiseDid, "Bob", nonce: "nonce-g2")
    _ = await harness.repository.storeIncomingInvite(resent)
    let storedId = try #require(
      try await harness.invites.findIncomingInvite(nonce: "nonce-g2", groupId: Self.g2)?.id)
    _ = await harness.repository.rejectIncomingInvite(inviteId: storedId)

    // When Bob sends it again, the user ignores it again, and Bob sends it a third time
    resent.receivedAt = 2_000
    _ = await harness.repository.storeIncomingInvite(resent)
    let revived = try await harness.invites.getPendingIncomingInvitesSnapshot()
    _ = await harness.repository.rejectIncomingInvite(inviteId: storedId)
    resent.receivedAt = 3_000
    _ = await harness.repository.storeIncomingInvite(resent)

    // Then the first resend showed it again, and the second stays dropped
    #expect(revived.map(\.id) == [storedId])
    #expect(try await harness.invites.getPendingIncomingInvitesSnapshot().isEmpty)
  }

  @Test("should settle a waiting invite as joined when it is sent again after we joined elsewhere")
  func settlesAWaitingInviteOnceWeAreIn() async throws {
    // Given Bob's invite waits, and we then joined G2 through somebody else
    let first = invite(Self.g2, Self.bobG2Did, Self.bobPairwiseDid, "Bob", nonce: "nonce-g2")
    _ = await harness.repository.storeIncomingInvite(first)
    let storedId = try #require(
      try await harness.invites.findIncomingInvite(nonce: "nonce-g2", groupId: Self.g2)?.id)
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g2, groupDid: "did:key:zOurGroupDidG20000000", displayName: "Me",
        isSelf: true, addedAt: 1_000))

    // When Bob sends the invite again
    _ = await harness.repository.storeIncomingInvite(first)

    // Then it no longer waits in the modal
    #expect(
      try await harness.invites.getIncomingInviteById(storedId)?.status
        == GroupInviteStatus.accepted.rawValue)
    #expect(try await harness.invites.getPendingIncomingInvitesSnapshot().isEmpty)
  }

  // MARK: - Helpers

  private func joinThroughBob() async throws {
    _ = try groupSuccess(
      await harness.repository.storeIncomingInvite(
        invite(Self.g1, Self.bobG1Did, Self.bobPairwiseDid, "Bob", nonce: "nonce-g1")))
    let stored = try #require(
      try await harness.invites.findIncomingInvite(nonce: "nonce-g1", groupId: Self.g1),
      "Bob's invite to G1 is stored")
    #expect(stored.status == "PENDING")
    let joined = await harness.repository.acceptIncomingInvite(
      inviteId: stored.id, ourDisplayName: "David")
    #expect(joined.value == Self.g1)
  }

  private func invite(
    _ groupId: String, _ inviterGroupDid: String, _ inviterPairwiseDid: String,
    _ inviterName: String, nonce: String
  ) -> IncomingGroupInvite {
    IncomingGroupInvite(
      groupId: groupId, inviterGroupDid: inviterGroupDid, inviterPairwiseDid: inviterPairwiseDid,
      inviterName: inviterName, nonce: nonce, receivedAt: 1_000, groupName: "Group \(groupId)",
      bundle: testInviterBundle)
  }

  private func storedInvite(
    _ id: String, _ groupId: String, _ inviterPairwiseDid: String, _ status: String
  ) -> IncomingGroupInviteRecord {
    IncomingGroupInviteRecord(
      id: id, groupId: groupId, inviterGroupDid: "did:key:zInviterGroupDid-\(id)",
      inviterPairwiseDid: inviterPairwiseDid, inviterName: "Inviter \(id)", nonce: "nonce-\(id)",
      receivedAt: 1_000, status: status, rk: testInviterRk)
  }

  private func currentMember(_ groupId: String, _ groupDid: String) -> GroupMemberRecord {
    GroupMemberRecord(groupId: groupId, groupDid: groupDid, displayName: "Member", addedAt: 2_000)
  }
}
