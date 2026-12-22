import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// Deleting the Navia keys of the group DIDs whose membership ended (`docs/protocols/groups.md`,
/// "Leaving and removal" and E4.1b), over the real `GroupRepositoryImpl` on a real database. Ported
/// from nyx-android's `GroupRepositoryImplEndedKeysTest`.
///
/// Leaving a group, or being removed from one, records the membership as ended. Its DID's keys are
/// deleted only once no `group-leave` and no `group-remove` is queued from it, and never while one
/// of our member rows holds it or we are in the group again; a membership that ended after the
/// cutoff waits. The deletion is idempotent, stops when Navia is closed, and a late accept of an
/// invite from a DID whose keys are gone queues nothing that could never be packed.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplEndedKeysTests {
  static let groupID = "group-uuid-1"
  static let otherGroupID = "group-uuid-2"
  static let ourGroupDID = "did:key:zOurGroupDid000000000"
  static let ourOtherGroupDID = "did:key:zOurGroupDid111111111"
  static let ourNewGroupDID = "did:key:zOurGroupDid222222222"
  static let bobGroupDID = "did:key:zBobGroupDid000000000"
  static let carolGroupDID = "did:key:zCarolGroupDid00000000"
  static let erinGroupDID = "did:key:zErinGroupDid000000000"
  static let everything = Int64.max

  let harness: GroupHarness

  init() throws {
    harness = try GroupHarness()
  }

  @Test("should delete the keys of the DID we left from once its leave went out, and only once")
  func deletesTheKeysOnce() async throws {
    // Given we left a group and every member got the leave
    try await givenGroup(Self.groupID, ourGroupDid: Self.ourGroupDID, creator: Self.bobGroupDID)
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))
    #expect(try await harness.repository.getGroupsWithPendingLeave().isEmpty)

    // When the sweep deletes the keys of ended memberships, twice
    let first = try groupSuccess(await deleteKeys())
    let second = try groupSuccess(await deleteKeys())

    // Then the DID's keys went once, and are recorded as gone
    #expect(first == 1)
    #expect(second == 0)
    #expect(harness.navia.removals == [Self.ourGroupDID])
    #expect(try await harness.endedMemberships.areKeysDeleted(ourGroupDid: Self.ourGroupDID))
  }

  @Test("should forget the pay marks of our group DID and of the members once the leave went out")
  func forgetsTheMarksOfALeftGroup() async throws {
    try await givenGroup(Self.groupID, ourGroupDid: Self.ourGroupDID, creator: Self.bobGroupDID)

    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))

    #expect(
      Set(harness.funding.forgotten.joined()) == [
        Self.ourGroupDID, Self.bobGroupDID, Self.carolGroupDID,
      ])
  }

  @Test("should forget the pay marks of a member the creator removed")
  func forgetsTheMarksOfARemovedMember() async throws {
    try await givenGroup(Self.groupID, ourGroupDid: Self.ourGroupDID, creator: Self.ourGroupDID)

    _ = await harness.repository.removeMember(
      groupId: Self.groupID, memberGroupDid: Self.carolGroupDID)

    #expect(Set(harness.funding.forgotten.joined()) == [Self.carolGroupDID])
  }

  @Test("should keep the keys while the leave is still owed, and delete them once it went out")
  func keepsTheKeysWhileTheLeaveIsOwed() async throws {
    // Given we left while offline, so the leave is still queued from the DID
    try await givenGroup(Self.groupID, ourGroupDid: Self.ourGroupDID, creator: Self.bobGroupDID)
    harness.webSocket.connected = false
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))

    // Then the keys stay: the leave has to be packed from them
    #expect(try groupSuccess(await deleteKeys()) == 0)
    #expect(harness.navia.removals.isEmpty)

    // And once the leave went out, they go
    harness.webSocket.connected = true
    _ = try groupSuccess(await harness.repository.resendPendingLeave(groupId: Self.groupID))
    #expect(try groupSuccess(await deleteKeys()) == 1)
    #expect(harness.navia.removals == [Self.ourGroupDID])
  }

  @Test("should keep the keys while a removal is still owed from the DID")
  func keepsTheKeysWhileARemovalIsOwed() async throws {
    // Given we left a group whose leave went out, but a removal from that DID is still queued
    try await givenGroup(Self.groupID, ourGroupDid: Self.ourGroupDID, creator: Self.ourGroupDID)
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))
    try await harness.removeOutbox.enqueue([
      GroupRemoveOutboxRecord(
        groupId: Self.groupID, removedDid: Self.carolGroupDID, recipientDid: Self.bobGroupDID,
        ourGroupDid: Self.ourGroupDID, queuedAt: 1)
    ])

    // Then
    #expect(try groupSuccess(await deleteKeys()) == 0)
    #expect(harness.navia.removals.isEmpty)

    // And once the removal went out, the keys go
    _ = try groupSuccess(await harness.repository.resendPendingRemove(groupId: Self.groupID))
    #expect(try groupSuccess(await deleteKeys()) == 1)
  }

  @Test("should never delete the keys of a DID one of our member rows still holds")
  func neverDeletesTheKeysOfAHeldDid() async throws {
    // Given an ended membership recorded for the DID we are in the group with
    try await givenGroup(Self.groupID, ourGroupDid: Self.ourGroupDID, creator: Self.bobGroupDID)
    _ = try await harness.endedMemberships.record(
      ended(Self.ourGroupDID, Self.groupID, endedAt: 1))

    // Then
    #expect(try groupSuccess(await deleteKeys()) == 0)
    #expect(harness.navia.removals.isEmpty)
  }

  @Test("should keep the old keys of a group we joined again under a new DID")
  func keepsTheOldKeysOfARejoinedGroup() async throws {
    // Given we left the group from one DID and are in it again under another
    try await givenGroup(Self.groupID, ourGroupDid: Self.ourGroupDID, creator: Self.bobGroupDID)
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))
    try await harness.members.insertMember(
      member(Self.ourNewGroupDID, Self.groupID, isSelf: true, addedByDid: Self.bobGroupDID))

    // Then the old DID keeps its keys while we are in the group
    #expect(try groupSuccess(await deleteKeys()) == 0)
    #expect(harness.navia.removals.isEmpty)
  }

  @Test("should spare a membership that ended after the cutoff")
  func sparesAMembershipThatEndedAfterTheCutoff() async throws {
    // Given we left a group just now and the leave went out
    try await givenGroup(Self.groupID, ourGroupDid: Self.ourGroupDID, creator: Self.bobGroupDID)
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))

    // Then a pass whose cutoff is before the leave leaves its keys alone
    #expect(
      try groupSuccess(await harness.repository.deleteKeysOfEndedMemberships(endedBefore: 0)) == 0)
    #expect(harness.navia.removals.isEmpty)
  }

  @Test("should stop the pass when Navia is closed and keep the keys recorded as present")
  func stopsThePassWhenNaviaIsClosed() async throws {
    // Given two ended memberships, and Navia closed by the app lock
    _ = try await harness.endedMemberships.record(
      ended(Self.ourGroupDID, Self.groupID, endedAt: 1))
    _ = try await harness.endedMemberships.record(
      ended(Self.ourOtherGroupDID, Self.otherGroupID, endedAt: 2))
    harness.navia.answerRemovals { _ in throw NaviaClosedError() }

    // When
    let result = await deleteKeys()

    // Then the pass stopped at the first DID, and neither is recorded as deleted
    #expect(try groupSuccess(result) == 0)
    #expect(harness.navia.removals.count == 1)
    #expect(try await !harness.endedMemberships.areKeysDeleted(ourGroupDid: Self.ourGroupDID))
    #expect(try await !harness.endedMemberships.areKeysDeleted(ourGroupDid: Self.ourOtherGroupDID))
  }

  @Test("should go on to the next DID when one cannot be deleted")
  func goesOnToTheNextDid() async throws {
    // Given two ended memberships, the first of whose keys the store fails to delete
    _ = try await harness.endedMemberships.record(
      ended(Self.ourGroupDID, Self.groupID, endedAt: 1))
    _ = try await harness.endedMemberships.record(
      ended(Self.ourOtherGroupDID, Self.otherGroupID, endedAt: 2))
    harness.navia.answerRemovals { did in
      if did == Self.ourGroupDID { throw TestFailure("store failed") }
    }

    // When
    let deleted = try groupSuccess(await deleteKeys())

    // Then the second went, and the first waits for a later pass
    #expect(deleted == 1)
    #expect(harness.navia.removals.contains(Self.ourOtherGroupDID))
    #expect(
      try await harness.endedMemberships.getWithKeysEndedBefore(endedBefore: Self.everything)
        .map(\.ourGroupDid) == [Self.ourGroupDID])
  }

  @Test("should delete the keys of the DID the creator removed us from")
  func deletesTheKeysOfTheDidWeWereRemovedFrom() async throws {
    // Given Bob, who created the group, removed us; nothing is owed from our DID
    try await givenGroup(Self.groupID, ourGroupDid: Self.ourGroupDID, creator: Self.bobGroupDID)
    try await harness.handle(removal(from: Self.bobGroupDID, did: Self.ourGroupDID))

    // When
    let deleted = try groupSuccess(await deleteKeys())

    // Then
    #expect(deleted == 1)
    #expect(harness.navia.removals == [Self.ourGroupDID])
  }

  @Test("should queue no leave for a late accept once the keys of the invite's DID are gone")
  func queuesNoLeaveOnceTheKeysAreGone() async throws {
    // Given we invited Erin, left the group, and the DID's keys are gone
    try await givenGroup(Self.groupID, ourGroupDid: Self.ourGroupDID, creator: Self.bobGroupDID)
    try await harness.invites.insertGroupInvite(
      GroupInviteRecord(
        id: "invite-erin", groupId: Self.groupID,
        inviteePairwiseDid: "did:key:zErinPairwise00000000",
        inviterGroupDid: Self.ourGroupDID, nonce: "nonce-erin", contactName: "Erin",
        createdAt: 1_000, status: "PENDING"))
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))
    _ = try groupSuccess(await deleteKeys())
    let packsBefore = harness.navia.packs.count

    // When Erin's accept arrives
    let claimed = try await harness.handle(accept(from: Self.erinGroupDID, nonce: "nonce-erin"))

    // Then nothing is queued from the DID, and nothing is packed from it
    #expect(claimed)
    #expect(try await harness.leaveOutbox.getQueued(groupId: Self.groupID).isEmpty)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.erinGroupDID) == nil
    )
    #expect(harness.navia.packs.count == packsBefore)
  }

  @Test("should forget the ended membership of a deleted group once its keys are gone")
  func forgetsTheEndedMembershipOfADeletedGroup() async throws {
    // Given we left a group, its keys are gone, and the conversation was deleted
    try await givenGroup(Self.groupID, ourGroupDid: Self.ourGroupDID, creator: Self.bobGroupDID)
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.groupID))
    _ = try groupSuccess(await deleteKeys())
    try await harness.conversations.deleteConversationById(Self.groupID)

    // When the next pass runs
    _ = try groupSuccess(await deleteKeys())

    // Then the deleted group keeps none of its DIDs at rest
    #expect(
      try await harness.endedMemberships.getWithKeysEndedBefore(endedBefore: Self.everything)
        .isEmpty)
    #expect(try await !harness.endedMemberships.areKeysDeleted(ourGroupDid: Self.ourGroupDID))
  }

  // MARK: - Helpers

  private func deleteKeys() async -> AppResult<Int> {
    await harness.repository.deleteKeysOfEndedMemberships(endedBefore: Self.everything)
  }

  /// Our self row (naming `creator`), Bob and Carol, and an ACTIVE group conversation naming the
  /// three.
  private func givenGroup(_ groupId: String, ourGroupDid: String, creator: String) async throws {
    try await harness.members.insertMember(
      member(
        ourGroupDid, groupId, isSelf: true, adminDid: creator,
        addedByDid: creator == ourGroupDid ? nil : Self.bobGroupDID))
    try await harness.members.insertMember(member(Self.bobGroupDID, groupId))
    try await harness.members.insertMember(member(Self.carolGroupDID, groupId))
    try await harness.conversations.insertConversation(
      conversationRecord(
        id: groupId, type: .group, name: "Projekat",
        participants: [
          participant(ourGroupDid, "Member", isCurrentUser: true, joinedAt: 1_000),
          participant(Self.bobGroupDID, "Member", isCurrentUser: false, joinedAt: 1_000),
          participant(Self.carolGroupDID, "Member", isCurrentUser: false, joinedAt: 1_000),
        ], timestamp: 1_000))
  }

  private func member(
    _ did: String, _ groupId: String, isSelf: Bool = false, adminDid: String? = nil,
    addedByDid: String? = nil
  ) -> GroupMemberRecord {
    GroupMemberRecord(
      groupId: groupId, groupDid: did, displayName: "Member", isSelf: isSelf, addedAt: 1_000,
      addedByDid: addedByDid, adminDid: adminDid)
  }

  private func ended(_ ourGroupDid: String, _ groupId: String, endedAt: Int64)
    -> EndedGroupMembershipRecord
  {
    EndedGroupMembershipRecord(
      ourGroupDid: ourGroupDid, groupId: groupId, reason: "LEFT", endedAt: endedAt)
  }

  private func removal(from: String, did: String) -> String {
    groupFrame(
      .groupRemove, id: "remove-1", from: from,
      body: jsonObject(["group_id": Self.groupID, "did": did]))
  }

  private func accept(from: String, nonce: String) -> String {
    groupFrame(
      .groupInviteAccept, id: "accept-1", from: from,
      body: jsonObject(["group_id": Self.groupID, "nonce": nonce, "name": "Erin"]))
  }
}
