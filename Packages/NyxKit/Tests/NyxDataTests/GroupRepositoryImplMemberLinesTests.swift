import Foundation
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// The system lines a group's member changes write into its chat, over a real database: nyx-android's
/// `GroupRepositoryImplMemberLinesTest`. A line is written in the transaction that changes the member
/// table, only on the outcome that wrote the change, and leaves the conversation's time and unread
/// count alone.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplMemberLinesTests {
  static let groupID = "group-uuid-1"
  static let ourGroupDID = "did:key:zOurGroupDid000000000"
  static let bobGroupDID = "did:key:zBobGroupDid000000000"
  static let carolGroupDID = "did:key:zCarolGroupDid00000000"
  static let daveGroupDID = "did:key:zDaveGroupDid000000000"
  static let erinGroupDID = "did:key:zErinGroupDid000000000"
  static let malloryGroupDID = "did:key:zMalloryGroupDid00000"
  static let receivedAt: Int64 = 5_000

  let harness: GroupHarness

  init() async throws {
    harness = try GroupHarness()
  }

  @Test("writes one left line for a leave, and none for the same leave again")
  func leave() async throws {
    try await givenGroup(creator: Self.bobGroupDID)

    _ = await harness.repository.recordMemberLeft(
      groupId: Self.groupID, memberGroupDid: Self.carolGroupDID, receivedAt: Self.receivedAt)
    #expect(
      try await lines() == [.memberChanged(event: .left, memberDid: Self.carolGroupDID, byDid: nil)]
    )
    #expect(try await rows().map(\.timestamp) == [Self.receivedAt])

    _ = await harness.repository.recordMemberLeft(
      groupId: Self.groupID, memberGroupDid: Self.carolGroupDID, receivedAt: Self.receivedAt)
    #expect(try await lines().count == 1)
    try await expectConversationUntouched()
  }

  @Test("writes one removed line naming the creator, and none when the same removal repeats")
  func creatorRemoval() async throws {
    try await givenGroup(creator: Self.bobGroupDID)

    _ = await harness.repository.recordMemberRemoved(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      removedGroupDid: Self.carolGroupDID, receivedAt: Self.receivedAt)
    #expect(
      try await lines()
        == [
          .memberChanged(
            event: .removed, memberDid: Self.carolGroupDID, byDid: Self.bobGroupDID)
        ])
    #expect(try await rows().map(\.timestamp) == [Self.receivedAt])

    _ = await harness.repository.recordMemberRemoved(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      removedGroupDid: Self.carolGroupDID, receivedAt: Self.receivedAt)
    _ = await harness.repository.recordMemberLeft(
      groupId: Self.groupID, memberGroupDid: Self.carolGroupDID, receivedAt: Self.receivedAt)
    #expect(try await lines().count == 1)
    try await expectConversationUntouched()
  }

  @Test("writes no line for a removal of an unknown DID or of us")
  func removalWithoutALine() async throws {
    try await givenGroup(creator: Self.bobGroupDID)

    _ = await harness.repository.recordMemberRemoved(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      removedGroupDid: Self.malloryGroupDID, receivedAt: Self.receivedAt)
    #expect(try await lines().isEmpty)

    _ = await harness.repository.recordMemberRemoved(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      removedGroupDid: Self.ourGroupDID, receivedAt: Self.receivedAt)
    #expect(try await lines().isEmpty)
  }

  @Test("forgets the pay marks of our group DID when the creator removes us")
  func removalOfUsForgetsTheMarks() async throws {
    try await givenGroup(creator: Self.bobGroupDID)

    _ = await harness.repository.recordMemberRemoved(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      removedGroupDid: Self.ourGroupDID, receivedAt: Self.receivedAt)

    #expect(harness.funding.forgotten == [[Self.ourGroupDID]])
  }

  @Test("writes one removed line naming us when we remove a member as the creator")
  func removalAsCreator() async throws {
    try await givenGroup(creator: Self.ourGroupDID)

    _ = await harness.repository.removeMember(
      groupId: Self.groupID, memberGroupDid: Self.carolGroupDID)

    #expect(
      try await lines()
        == [
          .memberChanged(
            event: .removed, memberDid: Self.carolGroupDID, byDid: Self.ourGroupDID)
        ])
    #expect(try await rows().map(\.timestamp) == [GroupHarness.now])
  }

  @Test("writes one joined line for an accept, and none for the same accept again")
  func accept() async throws {
    try await givenGroup(creator: Self.ourGroupDID)
    try await harness.invites.insertGroupInvite(
      GroupInviteRecord(
        id: "invite-erin", groupId: Self.groupID,
        inviteePairwiseDid: "did:key:zErinPairwise00000000",
        inviterGroupDid: Self.ourGroupDID, nonce: "nonce-erin", contactName: "Erin",
        createdAt: 4_000, status: "PENDING"))

    _ = await harness.repository.markInviteAccepted(
      nonce: "nonce-erin", accepterGroupDid: Self.erinGroupDID, accepterName: "Erin",
      accepterPairwiseDid: nil, receivedAt: Self.receivedAt)
    #expect(
      try await lines() == [
        .memberChanged(event: .joined, memberDid: Self.erinGroupDID, byDid: nil)
      ])
    #expect(try await rows().map(\.timestamp) == [Self.receivedAt])

    _ = await harness.repository.markInviteAccepted(
      nonce: "nonce-erin", accepterGroupDid: Self.erinGroupDID, accepterName: "Erin",
      accepterPairwiseDid: nil, receivedAt: Self.receivedAt)
    #expect(try await lines().count == 1)
    try await expectConversationUntouched()
  }

  @Test("writes a joined line for a roster member listed after us, and none the second time")
  func rosterAfterUs() async throws {
    try await givenGroup(creator: Self.bobGroupDID)

    let roster = [
      GroupMember(name: "Bobo", groupDid: Self.bobGroupDID),
      GroupMember(name: "Alice", groupDid: Self.ourGroupDID),
      GroupMember(name: "Caty", groupDid: Self.carolGroupDID),
      GroupMember(name: "Dave", groupDid: Self.daveGroupDID),
    ]
    _ = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID, members: roster,
      receivedAt: Self.receivedAt)
    #expect(
      try await lines() == [
        .memberChanged(event: .joined, memberDid: Self.daveGroupDID, byDid: nil)
      ])
    #expect(try await rows().map(\.timestamp) == [Self.receivedAt])

    _ = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID, members: roster,
      receivedAt: Self.receivedAt)
    #expect(try await lines().count == 1)
    try await expectConversationUntouched()
  }

  @Test("owes the group's name to a member a roster adds and to one who accepts")
  func owesTheGroupName() async throws {
    try await givenGroup(creator: Self.ourGroupDID)
    _ = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: [
        GroupMember(name: "Bobo", groupDid: Self.bobGroupDID),
        GroupMember(name: "Alice", groupDid: Self.ourGroupDID),
        GroupMember(name: "Caty", groupDid: Self.carolGroupDID),
        GroupMember(name: "Dave", groupDid: Self.daveGroupDID),
      ], receivedAt: Self.receivedAt)
    #expect(
      harness.controlOutbox.calls
        == [.oweGroupInfo(groupId: Self.groupID, memberDids: [Self.daveGroupDID])])

    try await harness.invites.insertGroupInvite(
      GroupInviteRecord(
        id: "invite-erin", groupId: Self.groupID,
        inviteePairwiseDid: "did:key:zErinPairwise00000000",
        inviterGroupDid: Self.ourGroupDID, nonce: "nonce-erin", contactName: "Erin",
        createdAt: 4_000, status: "PENDING"))
    _ = await harness.repository.markInviteAccepted(
      nonce: "nonce-erin", accepterGroupDid: Self.erinGroupDID, accepterName: "Erin",
      accepterPairwiseDid: nil, receivedAt: Self.receivedAt)
    #expect(
      harness.controlOutbox.calls.last
        == .oweGroupInfo(groupId: Self.groupID, memberDids: [Self.erinGroupDID]))
  }

  @Test("writes no line for a roster member listed before us")
  func rosterBeforeUs() async throws {
    try await givenGroup(creator: Self.bobGroupDID)

    _ = await harness.repository.updateGroupMembers(
      groupId: Self.groupID, senderGroupDid: Self.bobGroupDID,
      members: [
        GroupMember(name: "Dave", groupDid: Self.daveGroupDID),
        GroupMember(name: "Bobo", groupDid: Self.bobGroupDID),
        GroupMember(name: "Alice", groupDid: Self.ourGroupDID),
      ], receivedAt: Self.receivedAt)

    #expect(try await lines().isEmpty)
    #expect(
      try await harness.members.getMember(groupId: Self.groupID, groupDid: Self.daveGroupDID) != nil
    )
  }

  @Test("writes no line for a group without a conversation")
  func noConversation() async throws {
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.groupID, groupDid: Self.ourGroupDID, displayName: "Alice", isSelf: true,
        addedAt: 1_000, adminDid: Self.bobGroupDID))
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.groupID, groupDid: Self.carolGroupDID, displayName: "Caty", isSelf: false,
        addedAt: 3_000))

    let result = await harness.repository.recordMemberLeft(
      groupId: Self.groupID, memberGroupDid: Self.carolGroupDID, receivedAt: Self.receivedAt)

    #expect(try groupSuccess(result) == .left)
    #expect(try await rows().isEmpty)
  }

  // MARK: - Helpers

  private func rows() async throws -> [MessageRecord] {
    try await first(harness.messages.getMessagesForConversation(Self.groupID)) ?? []
  }

  private func lines() async throws -> [SystemLine] {
    try await rows().compactMap { SystemLineCodec.decode($0.content) }
  }

  private func expectConversationUntouched() async throws {
    let conversation = try #require(
      try await harness.conversations.getConversationById(Self.groupID))
    #expect(conversation.timestamp == 3_000)
    #expect(conversation.unreadCount == 0)
  }

  /// Our self row naming `creator`, Bob, Carol, and a group conversation naming the three.
  private func givenGroup(creator: String) async throws {
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.groupID, groupDid: Self.ourGroupDID, displayName: "Alice", isSelf: true,
        addedAt: 1_000, addedByDid: creator == Self.ourGroupDID ? nil : Self.bobGroupDID,
        adminDid: creator))
    for (did, name, at) in [
      (Self.bobGroupDID, "Bobo", Int64(2_000)), (Self.carolGroupDID, "Caty", 3_000),
    ] {
      try await harness.members.insertMember(
        GroupMemberRecord(
          groupId: Self.groupID, groupDid: did, displayName: name, isSelf: false, addedAt: at))
    }
    try await harness.conversations.insertConversation(
      ConversationMapper.toEntity(
        Conversation(
          id: Self.groupID, name: "Projekat",
          participants: [
            participant(Self.ourGroupDID, "Alice", isCurrentUser: true, joinedAt: 1_000),
            participant(Self.bobGroupDID, "Bobo", isCurrentUser: false, joinedAt: 1_000),
            participant(Self.carolGroupDID, "Caty", isCurrentUser: false, joinedAt: 1_000),
          ], lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 1_000,
          updatedAt: 3_000, type: .group, status: .active, avatarUrl: nil)))
  }
}
