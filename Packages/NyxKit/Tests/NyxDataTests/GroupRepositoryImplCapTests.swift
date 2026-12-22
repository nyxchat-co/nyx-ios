import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// The cap of `AppConstants.Group.maxMembers` members per group
/// (navia's `docs/protocol.md`), on a real database: an invite is refused once the group is
/// full, an accept of one sent before is rejected, and a roster adds members only up to the cap.
/// Ported from nyx-android's `GroupRepositoryImplTest` cap cases.
///
/// We are Carol, who created G1.
@Suite(.timeLimit(.minutes(2)))
struct GroupRepositoryImplCapTests {
  static let g1 = "group-uuid-1"
  static let ourPairwiseDid = "did:key:zOurPairwise000000000"
  static let davidPairwiseDid = "did:key:zDavidPairwise00000000"
  static let ourG1Did = "did:key:zOurGroupDidG10000000"
  static let davidG1Did = "did:key:zDavidGroupDidG1000000"

  let harness: GroupHarness

  init() async throws {
    harness = try GroupHarness()
    harness.navia.mint(Self.ourG1Did)
    harness.navia.answerPacks { _ in "packed-control" }
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-david", ourDid: Self.ourPairwiseDid, peerDid: Self.davidPairwiseDid,
        peerName: "David", ourName: "Carol"))
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g1, groupDid: Self.ourG1Did, displayName: "Carol", isSelf: true,
        addedAt: 1_000, adminDid: Self.ourG1Did))
  }

  /// `count` current members besides us.
  private func fill(_ count: Int) async throws {
    for index in 0..<count {
      try await harness.members.insertMember(
        GroupMemberRecord(
          groupId: Self.g1, groupDid: "did:key:zMember\(index)", displayName: "Member \(index)",
          addedAt: 2_000, addedByDid: Self.ourG1Did))
    }
  }

  private func memberCount() async throws -> Int {
    try await harness.members.getOtherMemberDids(groupId: Self.g1).count + 1
  }

  @Test("should send an invite while the group has room for one more member")
  func invitesUpToTheCap() async throws {
    try await fill(AppConstants.Group.maxMembers - 2)

    let result = await harness.repository.sendGroupInvite(
      groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David")

    _ = try groupSuccess(result)
    #expect(harness.repositoryPacks.count == 1)
  }

  @Test("should refuse an invite once the group has the most members it may, and send nothing")
  func refusesAnInviteWhenFull() async throws {
    try await fill(AppConstants.Group.maxMembers - 1)
    #expect(try await memberCount() == AppConstants.Group.maxMembers)

    let result = await harness.repository.sendGroupInvite(
      groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David")

    let error = try groupFailure(result)
    #expect(error.message == "The group is full")
    #expect(try await harness.invites.getAllInvitesForGroup(groupId: Self.g1).isEmpty)
    #expect(harness.repositoryPacks.isEmpty)
    #expect(harness.navia.packs.isEmpty)
  }

  @Test("should reject the accept of an invite sent before the group filled up")
  func rejectsAnAcceptWhenFull() async throws {
    // Given an invite of ours to David is out
    _ = try groupSuccess(
      await harness.repository.sendGroupInvite(
        groupId: Self.g1, contactPairwiseDid: Self.davidPairwiseDid, contactName: "David"))
    let nonce = try #require(
      try await harness.invites.getAllInvitesForGroup(groupId: Self.g1).first?.nonce)
    // and the group fills up before he answers
    try await fill(AppConstants.Group.maxMembers - 1)

    // When his accept arrives
    let handled = try await harness.handle(
      groupFrame(
        .groupInviteAccept, id: "accept-1", from: Self.davidG1Did, to: [Self.ourG1Did],
        body: jsonObject([
          "group_id": Self.g1, "nonce": nonce, "name": "David", "invitee": Self.davidPairwiseDid,
        ])))

    // Then he is not added, and the invite is closed
    _ = handled
    #expect(try await harness.members.getMember(groupId: Self.g1, groupDid: Self.davidG1Did) == nil)
    #expect(try await harness.invites.findInviteByNonce(nonce)?.status == "REJECTED")
    #expect(try await memberCount() == AppConstants.Group.maxMembers)
  }

  @Test("should add the members of a roster only up to the cap")
  func rosterStopsAtTheCap() async throws {
    // Given a group with room for two more, whose creator we are not
    let harness = try GroupHarness()
    let ourDid = "did:key:zOurGroupDidG1Roster00"
    let creator = "did:key:zCreatorGroupDidG10000"
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g1, groupDid: ourDid, displayName: "Carol", isSelf: true, addedAt: 1_000,
        addedByDid: creator, adminDid: creator))
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.g1, groupDid: creator, displayName: "Bob", addedAt: 1_000))
    for index in 0..<(AppConstants.Group.maxMembers - 4) {
      try await harness.members.insertMember(
        GroupMemberRecord(
          groupId: Self.g1, groupDid: "did:key:zMember\(index)", displayName: "M\(index)",
          addedAt: 2_000, addedByDid: creator))
    }
    var entries = [("Bob", creator), ("Carol", ourDid)]
    for index in 0..<5 { entries.append(("New \(index)", "did:key:zNew\(index)")) }
    var body = jsonObject(["group_id": Self.g1])
    body.put("members", rosterMembers(entries.map { (name: $0.0, did: $0.1) }, admin: creator))

    // When a roster names five new members
    _ = try await harness.handle(
      groupFrame(.groupMembers, id: "roster-1", from: creator, to: [ourDid], body: body))

    // Then only the two that fit are added
    let count = try await harness.members.getOtherMemberDids(groupId: Self.g1).count + 1
    #expect(count == AppConstants.Group.maxMembers)
  }
}
