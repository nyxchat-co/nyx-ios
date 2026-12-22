import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// The receive side of `group-leave` (`docs/protocols/groups.md`, "Leaving and removal"), from the
/// wire frame to the rows. Ported from nyx-android's `GroupRepositoryImplLeaveTest`.
///
/// The real `IncomingGroupMessageHandler` drives the real `GroupRepositoryImpl` over a real
/// database, because what matters is what the tables hold afterwards: a leave is accepted only from
/// an authenticated sender, for a group we hold our own member record for, from a current member
/// other than us; it then turns that member's row into a tombstone, rewrites the group
/// conversation's participants and drops the member's queued roster, in one transaction. Every
/// frame here is claimed by the handler, which is what lets the pipeline ACK it, whether it was
/// applied or dropped.
///
/// The tombstone is what the rest of the group code reads afterwards: routing and sending skip it,
/// the DID-occupancy checks still count it, a stale roster does not bring the member back, and the
/// member's name still signs their old messages.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplLeaveTests {
  static let groupID = "group-uuid-1"
  static let otherGroupID = "group-uuid-2"
  static let ourGroupDID = "did:key:zOurGroupDid000000000"
  static let ourOtherGroupDID = "did:key:zOurGroupDid111111111"
  static let bobGroupDID = "did:key:zBobGroupDid000000000"
  static let carolGroupDID = "did:key:zCarolGroupDid00000000"
  static let daveGroupDID = "did:key:zDaveGroupDid000000000"
  static let malloryGroupDID = "did:key:zMalloryGroupDid00000"

  let harness: GroupHarness

  init() async throws {
    harness = try GroupHarness()
    // We are in a group with Bob and Carol, and both are still owed a roster
    try await givenGroup()
  }

  // MARK: - Accepted

  @Test(
    "should turn the member's row into a tombstone, rewrite the participants and drop their queued roster"
  )
  func tombstonesTheMember() async throws {
    // When Carol leaves
    let handled = try await harness.handle(leave(from: Self.carolGroupDID))

    // Then her row stays, marked as left now
    #expect(handled)
    let carol = try #require(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.carolGroupDID))
    #expect(carol.leftAt == GroupHarness.now)
    #expect(carol.leftReason == "LEFT")
    #expect(carol.displayName == "Caty")

    // And the conversation names only the members who remain, the creator still ADMIN
    let participants = try await participants()
    #expect(participants.map(\.userId) == [Self.ourGroupDID, Self.bobGroupDID])
    #expect(participants.first { $0.userId == Self.ourGroupDID }?.role == .admin)

    // And she is owed no roster any more, while Bob still is
    #expect(
      try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID)
        == [Self.bobGroupDID])

    // And the other members are untouched
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.bobGroupDID)?
        .leftAt == nil)
    #expect(try await harness.members.getSelfMember(groupId: Self.groupID)?.leftAt == nil)
  }

  @Test("should change nothing on a second leave from the same member")
  func secondLeaveChangesNothing() async throws {
    // Given Carol has left
    try await harness.handle(leave(from: Self.carolGroupDID))
    let tombstone = try await harness.members.getMember(
      groupId: Self.groupID, groupDid: Self.carolGroupDID)
    let conversation = try await harness.conversations.getConversationById(Self.groupID)
    try await harness.rosterOutbox.enqueue([
      GroupRosterOutboxRecord(
        groupId: Self.groupID, recipientDid: Self.bobGroupDID, queuedAt: 7_000)
    ])

    // When her leave arrives again
    let handled = try await harness.handle(leave(from: Self.carolGroupDID))
    let outcome = try groupSuccess(
      await harness.repository.recordMemberLeft(
        groupId: Self.groupID, memberGroupDid: Self.carolGroupDID))

    // Then it is claimed and nothing changed: not her row, not the conversation, not the queue
    #expect(handled)
    #expect(outcome == .alreadyLeft)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.carolGroupDID)
        == tombstone)
    #expect(try await harness.conversations.getConversationById(Self.groupID) == conversation)
    #expect(
      try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID)
        == [Self.bobGroupDID])
  }

  // MARK: - Dropped

  @Test("should drop a leave for a group we hold no member record of our own for")
  func dropsALeaveForAGroupNotOurs() async throws {
    // Given rows for another group in which we have no row of our own
    try await harness.members.insertMember(
      member(Self.daveGroupDID, "Dave", groupId: Self.otherGroupID, addedAt: 4_000))

    // When Dave leaves that group
    let handled = try await harness.handle(
      leave(from: Self.daveGroupDID, groupId: Self.otherGroupID))

    // Then
    #expect(handled)
    #expect(
      try groupSuccess(
        await harness.repository.recordMemberLeft(
          groupId: Self.otherGroupID, memberGroupDid: Self.daveGroupDID)) == .notOurGroup)
    #expect(
      try await harness.members.getMember(groupId: Self.otherGroupID, groupDid: Self.daveGroupDID)?
        .leftAt == nil)
    try await expectNothingChanged()
  }

  @Test("should drop a leave from a sender who is not a member of the group")
  func dropsALeaveFromANonMember() async throws {
    // When
    let handled = try await harness.handle(leave(from: Self.malloryGroupDID))

    // Then
    #expect(handled)
    #expect(
      try groupSuccess(
        await harness.repository.recordMemberLeft(
          groupId: Self.groupID, memberGroupDid: Self.malloryGroupDID)) == .unknownMember)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.malloryGroupDID)
        == nil)
    try await expectNothingChanged()
  }

  @Test("should drop a leave from one of our own group DIDs")
  func dropsALeaveFromOurOwnDid() async throws {
    // Given we are in a second group too
    try await harness.members.insertMember(
      member(Self.ourOtherGroupDID, "Alice", groupId: Self.otherGroupID, isSelf: true))

    // When a leave claims our DID in this group, or our DID of the other group
    let ours = try await harness.handle(leave(from: Self.ourGroupDID))
    let ourOther = try await harness.handle(leave(from: Self.ourOtherGroupDID))

    // Then both are claimed and nothing changed
    #expect(ours)
    #expect(ourOther)
    #expect(
      try groupSuccess(
        await harness.repository.recordMemberLeft(
          groupId: Self.groupID, memberGroupDid: Self.ourGroupDID)) == .ourOwnDid)
    #expect(
      try groupSuccess(
        await harness.repository.recordMemberLeft(
          groupId: Self.groupID, memberGroupDid: Self.ourOtherGroupDID)) == .ourOwnDid)
    #expect(try await harness.members.getSelfMember(groupId: Self.otherGroupID)?.leftAt == nil)
    try await expectNothingChanged()
  }

  // MARK: - The tombstone afterwards

  @Test("should route and send to the remaining members only once a member left")
  func routesAndSendsToTheRemainingMembers() async throws {
    // Given
    try await harness.handle(leave(from: Self.carolGroupDID))

    // Then sending skips Carol
    #expect(
      try await harness.repository.getOtherMemberDids(groupId: Self.groupID) == [Self.bobGroupDID])

    // And her frames, group messages included, resolve to no group, so they are dropped like a
    // stranger's
    #expect(try await harness.repository.findGroupIdByMemberDid(Self.carolGroupDID) == nil)
    #expect(try await harness.repository.findGroupIdByMemberDid(Self.bobGroupDID) == Self.groupID)

    // And the member list no longer lists her
    #expect(
      try await first(harness.repository.getGroupMembers(groupId: Self.groupID))?.map(\.groupDid)
        == [Self.ourGroupDID, Self.bobGroupDID])
  }

  @Test("should keep the name of a member who left for their old messages")
  func keepsTheNameOfAMemberWhoLeft() async throws {
    // Given
    try await harness.handle(leave(from: Self.carolGroupDID))

    // Then
    let senders = try #require(
      try await first(harness.repository.getGroupSenders(groupId: Self.groupID)))
    #expect(
      senders.filter { $0.groupDid == Self.carolGroupDID }
        == [GroupMember(name: "Caty", groupDid: Self.carolGroupDID)])
  }

  @Test(
    "should list the name of a member who left for the chat list and search, and nobody still in the group"
  )
  func listsTheNamesOfMembersWhoLeft() async throws {
    // Given nobody has left yet
    #expect(try await first(harness.repository.getLeftMemberNames()) == [:])

    // When Carol leaves
    try await harness.handle(leave(from: Self.carolGroupDID))

    // Then her name is listed under the group, though she is no participant any more
    #expect(
      try await first(harness.repository.getLeftMemberNames())
        == [Self.groupID: [Self.carolGroupDID: "Caty"]])
    #expect(try await !participants().map(\.userId).contains(Self.carolGroupDID))
  }

  @Test("should still count the DID of a member who left as spoken for")
  func stillCountsTheDidAsSpokenFor() async throws {
    // Given
    try await harness.handle(leave(from: Self.carolGroupDID))

    // Then the checks behind group DID uniqueness and WhistleRepositoryImpl.isDidAlreadyInUse still
    // see her
    #expect(
      try await harness.members.isGroupDidUsedOutside(
        groupDid: Self.carolGroupDID, groupId: Self.otherGroupID))
    #expect(try await harness.members.findMemberByGroupDid(Self.carolGroupDID) != nil)
  }

  @Test("should not bring back a member who left through a stale roster")
  func staleRosterBringsNobodyBack() async throws {
    // Given Carol has left
    try await harness.handle(leave(from: Self.carolGroupDID))
    let tombstone = try await harness.members.getMember(
      groupId: Self.groupID, groupDid: Self.carolGroupDID)

    // When Bob, who has not heard of it yet, sends a roster that still lists her under a new name
    let handled = try await harness.handle(
      roster(
        from: Self.bobGroupDID,
        [("Alice", Self.ourGroupDID), ("Bobo", Self.bobGroupDID), ("Carol", Self.carolGroupDID)]))

    // Then she stays left, under the name she had, and is no participant
    #expect(handled)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.carolGroupDID)
        == tombstone)
    #expect(try await participants().map(\.userId) == [Self.ourGroupDID, Self.bobGroupDID])
    #expect(
      try await harness.repository.getOtherMemberDids(groupId: Self.groupID) == [Self.bobGroupDID])
  }

  @Test("should refuse a roster from a member who left")
  func refusesARosterFromAMemberWhoLeft() async throws {
    // Given Carol has left
    try await harness.handle(leave(from: Self.carolGroupDID))

    // When she sends a roster naming somebody new
    let result = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.carolGroupDID,
      members: [GroupMember(name: "Mallory", groupDid: Self.malloryGroupDID)])

    // Then nobody is added
    _ = try groupFailure(result)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.malloryGroupDID)
        == nil)
    #expect(
      try await !harness.members.isMember(groupId: Self.groupID, groupDid: Self.malloryGroupDID))
  }

  // MARK: - Helpers

  /// Our self row, Bob and Carol, a group conversation naming all three, and a roster owed to Bob
  /// and Carol.
  private func givenGroup() async throws {
    try await harness.members.insertMember(
      member(Self.ourGroupDID, "Alice", isSelf: true, addedAt: 1_000))
    try await harness.members.insertMember(member(Self.bobGroupDID, "Bobo", addedAt: 2_000))
    try await harness.members.insertMember(member(Self.carolGroupDID, "Caty", addedAt: 3_000))
    try await harness.conversations.insertConversation(
      ConversationMapper.toEntity(
        Conversation(
          id: Self.groupID, name: "Projekat",
          participants: [
            participant(
              Self.ourGroupDID, "Alice", isCurrentUser: true, role: .admin, joinedAt: 1_000),
            participant(Self.bobGroupDID, "Bobo", isCurrentUser: false, joinedAt: 1_000),
            participant(Self.carolGroupDID, "Caty", isCurrentUser: false, joinedAt: 1_000),
          ], lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 1_000,
          updatedAt: 3_000, type: .group, status: .active, avatarUrl: nil)))
    try await harness.rosterOutbox.enqueue([
      GroupRosterOutboxRecord(
        groupId: Self.groupID, recipientDid: Self.bobGroupDID, queuedAt: 3_000),
      GroupRosterOutboxRecord(
        groupId: Self.groupID, recipientDid: Self.carolGroupDID, queuedAt: 3_000),
    ])
  }

  /// The group as `givenGroup()` left it.
  private func expectNothingChanged() async throws {
    let members = try await harness.members.getMembersForGroupSnapshot(groupId: Self.groupID)
    #expect(members.map(\.groupDid) == [Self.ourGroupDID, Self.bobGroupDID, Self.carolGroupDID])
    #expect(members.allSatisfy { $0.leftAt == nil && $0.leftReason == nil })
    #expect(
      try await participants().map(\.userId)
        == [Self.ourGroupDID, Self.bobGroupDID, Self.carolGroupDID])
    #expect(try await harness.conversations.getConversationById(Self.groupID)?.timestamp == 3_000)
    #expect(
      Set(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID))
        == [Self.bobGroupDID, Self.carolGroupDID])
  }

  private func participants() async throws -> [Participant] {
    ConversationMapper.toDomainModel(
      try #require(try await harness.conversations.getConversationById(Self.groupID))
    ).participants
  }

  private func member(
    _ did: String, _ name: String, groupId: String = Self.groupID, isSelf: Bool = false,
    addedAt: Int64 = 1_000
  ) -> GroupMemberRecord {
    GroupMemberRecord(
      groupId: groupId, groupDid: did, displayName: name, isSelf: isSelf, addedAt: addedAt)
  }

  /// A leave frame.
  private func leave(from: String, groupId: String = Self.groupID) -> String {
    groupFrame(.groupLeave, id: "leave-1", from: from, body: jsonObject(["group_id": groupId]))
  }

  private func roster(from: String, _ members: [(name: String, did: String)]) -> String {
    var body = jsonObject(["group_id": Self.groupID])
    body.put("members", rosterMembers(members))
    return groupFrame(.groupMembers, id: "roster-1", from: from, body: body)
  }
}
