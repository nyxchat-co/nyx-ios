import Foundation
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// The fixtures and helpers of `GroupRepositoryImplRemoveTests`.
extension GroupRepositoryImplRemoveTests {
  // MARK: - Helpers

  /// The member lists the Olm sessions were dropped for, in order.
  func peersRemoved() -> [[String]] {
    harness.naviaRepository.calls.compactMap { call in
      if case .ratchetPeersRemoved(_, let members) = call { members } else { nil }
    }
  }

  /// Our self row naming `creator` as the group's creator (nil: unknown), Bob, Carol and Dave, a
  /// group conversation naming all four, and a roster owed to Carol and Dave.
  func givenGroup(creator: String?) async throws {
    try await harness.members.insertMember(
      member(
        Self.ourGroupDID, "Alice", isSelf: true, adminDid: creator,
        addedByDid: creator == Self.ourGroupDID ? nil : Self.bobGroupDID))
    try await harness.members.insertMember(member(Self.bobGroupDID, "Bobo", addedAt: 2_000))
    try await harness.members.insertMember(member(Self.carolGroupDID, "Caty", addedAt: 3_000))
    try await harness.members.insertMember(member(Self.daveGroupDID, "Dave", addedAt: 4_000))
    try await harness.conversations.insertConversation(
      ConversationMapper.toEntity(
        Conversation(
          id: Self.groupID, name: "Projekat",
          participants: [
            participant(Self.ourGroupDID, "Alice", isCurrentUser: true, joinedAt: 1_000),
            participant(Self.bobGroupDID, "Bobo", isCurrentUser: false, joinedAt: 1_000),
            participant(Self.carolGroupDID, "Caty", isCurrentUser: false, joinedAt: 1_000),
            participant(Self.daveGroupDID, "Dave", isCurrentUser: false, joinedAt: 1_000),
          ], lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 1_000,
          updatedAt: 4_000, type: .group, status: .active, avatarUrl: nil)))
    try await harness.rosterOutbox.enqueue([
      GroupRosterOutboxRecord(
        groupId: Self.groupID, recipientDid: Self.carolGroupDID, queuedAt: 3_000),
      GroupRosterOutboxRecord(
        groupId: Self.groupID, recipientDid: Self.daveGroupDID, queuedAt: 4_000),
    ])
  }

  /// The group as `givenGroup` left it: every member current, the participants and the roster
  /// queue intact.
  func expectNothingChanged(sourceLocation: SourceLocation = #_sourceLocation)
    async throws
  {
    let all = [Self.ourGroupDID, Self.bobGroupDID, Self.carolGroupDID, Self.daveGroupDID]
    let members = try await harness.members.getMembersForGroupSnapshot(groupId: Self.groupID)
    #expect(members.map(\.groupDid) == all, sourceLocation: sourceLocation)
    #expect(
      members.allSatisfy { $0.leftAt == nil && $0.leftReason == nil },
      sourceLocation: sourceLocation)
    #expect(try await participants().map(\.userId) == all, sourceLocation: sourceLocation)
    #expect(
      Set(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.groupID))
        == [Self.carolGroupDID, Self.daveGroupDID], sourceLocation: sourceLocation)
    #expect(
      try await harness.conversations.getConversationById(Self.groupID)?.status == "ACTIVE",
      sourceLocation: sourceLocation)
    #expect(try await removedFrom().isEmpty, sourceLocation: sourceLocation)
  }

  /// Bob as a contact.
  func givenDirectChatWithBob() async throws {
    try await harness.conversations.insertConversation(
      directConversation(
        Self.directID, ourDid: Self.ourPairwiseDID, peerDid: Self.bobPairwiseDID, peerName: "Bob",
        ourName: "Alice"))
  }

  /// What joining a group through Bob needs from Navia; the mediator and `NaviaRepository` answer
  /// with success by default.
  func givenJoinMocks() {
    harness.navia.mint(Self.ourGroupDID)
  }

  /// Bob's invite, naming no creator, stored and accepted as "Alice".
  func joinThroughBobWithoutACreator() async throws {
    try await givenDirectChatWithBob()
    givenJoinMocks()
    _ = try groupSuccess(await harness.repository.storeIncomingInvite(invite(adminDid: nil)))
    let pending = try await harness.invites.getPendingIncomingInvitesSnapshot()
    try #require(pending.count == 1)
    _ = try groupSuccess(
      await harness.repository.acceptIncomingInvite(
        inviteId: pending[0].id, ourDisplayName: "Alice"))
  }

  func invite(adminDid: String?) -> IncomingGroupInvite {
    IncomingGroupInvite(
      groupId: Self.groupID, inviterGroupDid: Self.bobGroupDID,
      inviterPairwiseDid: Self.bobPairwiseDID, inviterName: "Bob", nonce: "nonce-1",
      receivedAt: 1_000, groupName: "Projekat", adminDid: adminDid, bundle: testInviterBundle)
  }

  func recordRemoved(_ sender: String, _ removed: String, groupId: String = Self.groupID)
    async throws -> GroupRemoveOutcome
  {
    try groupSuccess(
      await harness.repository.recordMemberRemoved(
        groupId: groupId, senderGroupDid: sender, removedGroupDid: removed))
  }

  func conversation() async throws -> Conversation {
    ConversationMapper.toDomainModel(
      try #require(try await harness.conversations.getConversationById(Self.groupID)))
  }

  func participants() async throws -> [Participant] {
    try await conversation().participants
  }

  func otherMemberDids() async throws -> Set<String> {
    Set(try await harness.repository.getOtherMemberDids(groupId: Self.groupID))
  }

  func leftAt(_ did: String) async throws -> Int64? {
    try await harness.members.getMember(groupId: Self.groupID, groupDid: did)?.leftAt
  }

  func leftReason(_ did: String) async throws -> String? {
    try await harness.members.getMember(groupId: Self.groupID, groupDid: did)?.leftReason
  }

  func removedFrom() async throws -> Set<String> {
    try #require(try await first(harness.repository.getGroupsWeWereRemovedFrom()))
  }

  func isGroupCreator(_ groupId: String) async throws -> Bool? {
    try await first(harness.repository.observeGroupAdmin(groupId: groupId))?.isUs
  }

  /// The DIDs of the roster entries a packed `group-members` frame marks `"admin": true`.
  func markedAdmins(_ message: String) throws -> [String] {
    let entries = try packedJSON(message).optJSONObject("body")?.optJSONArray("members")
    return (entries ?? JSONArray()).compactMap { $0?.objectValue }
      .filter { $0.optBoolean("admin") }
      .map { $0.optString("did") }
  }

  func member(
    _ did: String, _ name: String, groupId: String = Self.groupID, isSelf: Bool = false,
    addedAt: Int64 = 1_000, adminDid: String? = nil, addedByDid: String? = nil
  ) -> GroupMemberRecord {
    GroupMemberRecord(
      groupId: groupId, groupDid: did, displayName: name, isSelf: isSelf, addedAt: addedAt,
      addedByDid: addedByDid, adminDid: adminDid)
  }

  func message(_ id: String, sender: String) -> MessageRecord {
    MessageRecord(
      id: id, wireId: id, conversationId: Self.groupID, senderId: sender, content: "text of \(id)",
      timestamp: 5_000, status: "SENT", type: "TEXT")
  }

  static func packedFor(_ recipientDid: String) -> String { "packed-for:\(recipientDid)" }

  /// `index` padded to four digits.
  static func padded(_ index: Int) -> String {
    String(repeating: "0", count: max(0, 4 - String(index).count)) + String(index)
  }

  /// The removals kept for the group while its creator is unknown, oldest first, as
  /// `[sender, removed DID]`.
  func kept() async throws -> [[String]] {
    try await harness.pendingRemovals.getForGroup(groupId: Self.groupID)
      .map { [$0.senderDid, $0.removedDid] }
  }

  /// A removal frame.
  func remove(from: String, did: String, groupId: String = Self.groupID) -> String {
    groupFrame(
      .groupRemove, id: "remove-1", from: from,
      body: jsonObject(["group_id": groupId, "did": did]))
  }

  /// A roster frame; the entry whose DID is `admin` is marked `"admin": true`.
  func roster(from: String, _ members: (name: String, did: String)..., admin: String? = nil)
    -> String
  {
    var body = jsonObject(["group_id": Self.groupID])
    body.put("members", rosterMembers(members, admin: admin))
    return groupFrame(.groupMembers, id: "roster-1", from: from, body: body)
  }
}
