import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// One device in two groups that share a co-member, replayed against a real database. Ported from
/// nyx-android's `GroupRepositoryImplTwoGroupsTest`.
///
/// Group DIDs are minted per group, so Bob and Carol each carry a different DID in every group they
/// share with us. `GroupRepositoryImpl` refuses a group DID that is already spoken for outside the
/// group it is written into: a row in another group, or a participant of another conversation. The
/// conversation half of that check reads the participant lists that the repository mirrors from
/// the member table, so its answer depends on the order in which the invite, the accept and the
/// roster write members and participants. Every store here is the real one, so every lookup sees
/// exactly the rows the earlier steps wrote.
///
/// What has to hold in both directions:
/// - a co-member's DID in one group never blocks their different DID in the other, and each DID
///   routes to its own group;
/// - a DID already written somewhere else on the device is still refused.
///
/// A roster is built by a peer, so single roster frames are replayed here against real rows too:
/// DIDs holding LIKE wildcards, a frame longer than a group can be, and a roster that claims the
/// inviter's DID while our accept is waiting on the mediator.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplTwoGroupsTests {
  static let g1 = "group-uuid-1"
  static let g2 = "group-uuid-2"
  static let g3 = "group-uuid-3"
  static let directWithBob = "direct-bob"
  static let ourPairwiseDid = "did:key:zOurPairwise000000000"
  static let bobPairwiseDid = "did:key:zBobPairwise000000000"
  static let ourG1Did = "did:key:zOurGroupDidG10000000"
  static let ourG2Did = "did:key:zOurGroupDidG20000000"
  static let bobG1Did = "did:key:zBobGroupDidG10000000"
  static let bobG2Did = "did:key:zBobGroupDidG20000000"
  static let carolG1Did = "did:key:zCarolGroupDidG1000000"
  static let carolG2Did = "did:key:zCarolGroupDidG2000000"
  static let danG2Did = "did:key:zDanGroupDidG20000000"

  let harness: GroupHarness

  init() async throws {
    harness = try GroupHarness()
    // Each group we create or join mints the next of our group DIDs
    harness.navia.mint(Self.ourG1Did, Self.ourG2Did)
    // Bob is a contact: the pairwise chat every invite from him travels over
    try await harness.conversations.insertConversation(
      directConversation(
        Self.directWithBob, ourDid: Self.ourPairwiseDid, peerDid: Self.bobPairwiseDid,
        peerName: "Bob"))
  }

  // MARK: - Invitee side

  @Test("should route a co-member's two group DIDs to their own groups after joining both")
  func routesACoMembersDidsAfterJoiningBoth() async throws {
    // Given Bob brought us into G1, and his roster there names Carol
    try await joinThroughBob(Self.g1, Self.bobG1Did, nonce: "nonce-g1")
    try await applyRosterFromBob(
      Self.g1, Self.bobG1Did, Self.ourG1Did, GroupMember(name: "Carol", groupDid: Self.carolG1Did))

    // When Bob invites us to G2, where he and Carol carry DIDs of their own
    let secondInvite = try #require(
      try await receiveInviteFromBob(Self.g2, Self.bobG2Did, nonce: "nonce-g2"),
      "the invite to G2 is stored")
    let joined = await harness.repository.acceptIncomingInvite(
      inviteId: secondInvite.id, ourDisplayName: "David")
    #expect(joined.value == Self.g2)
    try await applyRosterFromBob(
      Self.g2, Self.bobG2Did, Self.ourG2Did, GroupMember(name: "Carol", groupDid: Self.carolG2Did))

    // Then Carol is a member of each group under that group's DID
    #expect(
      try await harness.memberDids(Self.g1) == [Self.ourG1Did, Self.bobG1Did, Self.carolG1Did])
    #expect(
      try await harness.memberDids(Self.g2) == [Self.ourG2Did, Self.bobG2Did, Self.carolG2Did])
    #expect(try await harness.memberDids(Self.g1) == participantDids(Self.g1))
    #expect(try await harness.memberDids(Self.g2) == participantDids(Self.g2))

    // And every DID routes to its own group, ours to none
    #expect(try await groupOf(Self.carolG1Did) == Self.g1)
    #expect(try await groupOf(Self.carolG2Did) == Self.g2)
    #expect(try await groupOf(Self.bobG1Did) == Self.g1)
    #expect(try await groupOf(Self.bobG2Did) == Self.g2)
    #expect(try await groupOf(Self.ourG1Did) == nil)
    #expect(try await groupOf(Self.ourG2Did) == nil)
  }

  @Test(
    "should store a repeat invite to a group we are in as accepted and handle it without a new DID")
  func storesARepeatInviteAsAccepted() async throws {
    // Given we joined G1 through Bob, so G1's own conversation names his G1 DID
    try await joinThroughBob(Self.g1, Self.bobG1Did, nonce: "nonce-g1")

    // When Bob invites us to G1 again under a new nonce
    let repeated = try await receiveInviteFromBob(Self.g1, Self.bobG1Did, nonce: "nonce-g1-again")

    // Then the invite is kept, because only the group it is for names that DID. It is stored as
    // accepted, and accepting it anyway mints nothing
    let stored = try #require(repeated)
    #expect(stored.status == "ACCEPTED")
    let joined = await harness.repository.acceptIncomingInvite(
      inviteId: stored.id, ourDisplayName: "David")
    #expect(joined.value == Self.g1)
    #expect(harness.navia.generated.count == 1)
    #expect(try await harness.memberDids(Self.g1) == [Self.ourG1Did, Self.bobG1Did])
  }

  @Test("should still refuse DIDs that another group or a pairwise chat holds")
  func stillRefusesDidsHeldElsewhere() async throws {
    // Given we are in G1 with Bob and Carol, and in G2 with Bob
    try await joinThroughBob(Self.g1, Self.bobG1Did, nonce: "nonce-g1")
    try await applyRosterFromBob(
      Self.g1, Self.bobG1Did, Self.ourG1Did, GroupMember(name: "Carol", groupDid: Self.carolG1Did))
    try await joinThroughBob(Self.g2, Self.bobG2Did, nonce: "nonce-g2")

    // When Bob's G2 roster names Carol by her G1 DID, us by ours, and Bob by his pairwise DID,
    // next to Dan, who is new
    try await applyRosterFromBob(
      Self.g2, Self.bobG2Did, Self.ourG2Did,
      GroupMember(name: "Carol", groupDid: Self.carolG1Did),
      GroupMember(name: "David", groupDid: Self.ourG1Did),
      GroupMember(name: "Bobby", groupDid: Self.bobPairwiseDid),
      GroupMember(name: "Dan", groupDid: Self.danG2Did))

    // And Bob invites us to a third group from his G1 DID
    let reusedInvite = try await receiveInviteFromBob(Self.g3, Self.bobG1Did, nonce: "nonce-g3")

    // Then only Dan joins G2, and the invite is dropped
    #expect(try await harness.memberDids(Self.g2) == [Self.ourG2Did, Self.bobG2Did, Self.danG2Did])
    #expect(reusedInvite == nil)

    // And G1's DIDs still route to G1 alone
    #expect(try await groupOf(Self.carolG1Did) == Self.g1)
    #expect(try await groupOf(Self.ourG1Did) == nil)
    #expect(try await groupOf(Self.bobPairwiseDid) == nil)
  }

  @Test(
    "should refuse the accept in its transaction when a roster claims the inviter's DID while ours is advertised"
  )
  func refusesTheAcceptWhenARosterClaimsTheInvitersDid() async throws {
    // Given we are in G1 through Bob, and his invite to G2 was stored while his G2 DID was free
    try await joinThroughBob(Self.g1, Self.bobG1Did, nonce: "nonce-g1")
    let invite = try #require(
      try await receiveInviteFromBob(Self.g2, Self.bobG2Did, nonce: "nonce-g2"),
      "the invite to G2 is stored")

    // And while the mediator ACKs our new G2 DID, Bob's G1 roster lists his G2 DID in G1
    let repository = harness.repository
    harness.advertiser.onAdvertise { did in
      guard did == Self.ourG2Did else { return }
      _ = await repository.updateGroupMembers(
        groupId: Self.g1, senderGroupDid: Self.bobG1Did,
        members: [
          GroupMember(name: "Bob", groupDid: Self.bobG1Did),
          GroupMember(name: "David", groupDid: Self.ourG1Did),
          GroupMember(name: "Mallory", groupDid: Self.bobG2Did),
        ])
    }

    // When
    let result = await harness.repository.acceptIncomingInvite(
      inviteId: invite.id, ourDisplayName: "David")

    // Then the accept went out, but nothing of G2 is written and the invite is rejected, the way
    // the check before minting refuses it
    _ = try groupFailure(result)
    #expect(
      harness.advertiser.advertises.contains {
        $0.did == Self.ourG2Did && $0.request == .opening(.chat)
      })
    #expect(try await harness.memberDids(Self.g2).isEmpty)
    #expect(try await harness.conversations.getConversationById(Self.g2) == nil)
    #expect(
      try await harness.invites.findIncomingInvite(nonce: "nonce-g2", groupId: Self.g2)?.status
        == "REJECTED")

    // And the DID the roster wrote stays in the one group that holds it
    #expect(try await groupOf(Self.bobG2Did) == Self.g1)

    // And our G2 DID, which nothing on this device holds, is withdrawn, while our G1 DID, whose
    // join committed, stays (an iOS addition: parity.md, Group DID of a failed create or accept)
    #expect(harness.advertiser.advertisedLater == [Self.ourG2Did])
  }

  // MARK: - One roster frame

  @Test(
    "should clear roster DIDs holding LIKE wildcards against the stored rows, with no lookup per entry"
  )
  func clearsRosterDidsHoldingLikeWildcards() async throws {
    // Given we are in G1 through Bob, so the device holds Bob's pairwise chat and G1's
    // conversation
    try await joinThroughBob(Self.g1, Self.bobG1Did, nonce: "nonce-g1")
    let candidateQueriesBefore = candidateQueries
    let scansBefore = participantScans

    // When Bob's roster names newcomers whose DIDs a LIKE would read as wildcards: `%` matches
    // every stored participant list, and `_` stands in for the P of Bob's pairwise DID
    let percentDid = "did:key:z%"
    let underscoreDid = "did:key:zBob_airwise000000000"
    try await applyRosterFromBob(
      Self.g1, Self.bobG1Did, Self.ourG1Did, GroupMember(name: "Percy", groupDid: percentDid),
      GroupMember(name: "Una", groupDid: underscoreDid))

    // Then neither matches a conversation it is not in, so both join
    #expect(
      try await harness.memberDids(Self.g1)
        == [Self.ourG1Did, Self.bobG1Did, percentDid, underscoreDid])
    #expect(try await harness.memberDids(Self.g1) == participantDids(Self.g1))

    // And the roster read the other conversations once, with no candidate query per entry
    #expect(candidateQueries - candidateQueriesBefore == 0)
    #expect(participantScans - scansBefore == 1)
  }

  @Test(
    "should apply no more roster entries than a group can hold and log the drop without a DID")
  func appliesNoMoreRosterEntriesThanAGroupHolds() async throws {
    // Given we are in G1 through Bob
    try await joinThroughBob(Self.g1, Self.bobG1Did, nonce: "nonce-g1")

    // When his roster lists him, us and as many newcomers again as a group can hold
    let newcomers = (1...AppConstants.Group.maxRosterEntries).map {
      GroupMember(name: "N\($0)", groupDid: "did:key:zNewcomer\($0)")
    }
    try await applyRosterFromBob(Self.g1, Self.bobG1Did, Self.ourG1Did, newcomers)

    // Then the entries past maxRosterEntries are never read, and of those read only the newcomers
    // that fit under the member cap apply: Bob, us and the first of the rest
    let applied = newcomers.prefix(AppConstants.Group.maxMembers - 2).map(\.groupDid)
    #expect(
      try await harness.memberDids(Self.g1)
        == Set([Self.ourG1Did, Self.bobG1Did] + applied))

    // And the drop is logged as fixed text. Warnings survive release builds, so this holds in
    // both.
    let warnings = harness.warnings
    #expect(
      warnings.contains("Roster has more entries than a group can hold; the excess is dropped"))
    #expect(!warnings.contains { $0.contains("did:") })
  }

  // MARK: - Inviter side

  @Test("should route a co-member's two group DIDs to their own groups in groups we created")
  func routesACoMembersDidsInGroupsWeCreated() async throws {
    // Given we created G1 and G2, and Bob accepted our invite to each from that group's DID
    let g1 = try groupSuccess(await harness.repository.createGroup(groupName: "Prvi")).id
    let g2 = try groupSuccess(await harness.repository.createGroup(groupName: "Drugi")).id
    _ = try groupSuccess(await acceptOurInvite(g1, "nonce-bob-g1", Self.bobG1Did, "Bob"))
    _ = try groupSuccess(await acceptOurInvite(g2, "nonce-bob-g2", Self.bobG2Did, "Bob"))

    // When Carol reaches G1 through Bob's roster and accepts our own invite to G2
    try await applyRosterFromBob(
      g1, Self.bobG1Did, Self.ourG1Did, GroupMember(name: "Carol", groupDid: Self.carolG1Did))
    let carolAccept = await acceptOurInvite(g2, "nonce-carol-g2", Self.carolG2Did, "Carol")

    // Then both writes land, each in its own group
    _ = try groupSuccess(carolAccept)
    #expect(try await harness.memberDids(g1) == [Self.ourG1Did, Self.bobG1Did, Self.carolG1Did])
    #expect(try await harness.memberDids(g2) == [Self.ourG2Did, Self.bobG2Did, Self.carolG2Did])
    #expect(try await harness.memberDids(g2) == participantDids(g2))
    #expect(try await groupOf(Self.carolG1Did) == g1)
    #expect(try await groupOf(Self.carolG2Did) == g2)
    #expect(try await groupOf(Self.bobG1Did) == g1)
    #expect(try await groupOf(Self.bobG2Did) == g2)
  }

  @Test(
    "should log an accept from a DID the group already lists as no new member, naming no DID")
  func logsARepeatAcceptAsNoNewMember() async throws {
    // Given we created G1 and Bob joined it
    let g1 = try groupSuccess(await harness.repository.createGroup(groupName: "Prvi")).id
    _ = try groupSuccess(await acceptOurInvite(g1, "nonce-bob-1", Self.bobG1Did, "Bob"))

    // When an accept for a second invite arrives from the DID he already joined with
    _ = try groupSuccess(await acceptOurInvite(g1, "nonce-bob-2", Self.bobG1Did, "Bob"))

    // Then only the first accept is logged as a join. Info lines are debug-only, so the lines are
    // looked for in debug builds alone; no build logs a DID for either.
    let lines = harness.sink.messages
    #if DEBUG
      #expect(lines.count { $0 == "Invite accepted; a new member joined the group" } == 1)
      #expect(
        lines.count { $0 == "Invite accepted; the accepter was already a member of the group" }
          == 1)
    #endif
    #expect(!lines.filter { $0.hasPrefix("Invite accepted") }.contains { $0.contains("did:") })
    #expect(try await harness.memberDids(g1) == [Self.ourG1Did, Self.bobG1Did])
  }

  // MARK: - Helpers

  /// Bob's invite to `groupId` arriving over the pairwise chat.
  ///
  /// - Returns: the row the intake stored, or nil when it dropped the invite.
  private func receiveInviteFromBob(_ groupId: String, _ bobGroupDid: String, nonce: String)
    async throws -> IncomingGroupInviteRecord?
  {
    let result = await harness.repository.storeIncomingInvite(
      IncomingGroupInvite(
        groupId: groupId, inviterGroupDid: bobGroupDid, inviterPairwiseDid: Self.bobPairwiseDid,
        inviterName: "Bob", nonce: nonce, receivedAt: 1_000, groupName: "Group \(groupId)",
        bundle: testInviterBundle))
    _ = try groupSuccess(result)
    return try await harness.invites.findIncomingInvite(nonce: nonce, groupId: groupId)
  }

  private func joinThroughBob(_ groupId: String, _ bobGroupDid: String, nonce: String)
    async throws
  {
    let invite = try #require(
      try await receiveInviteFromBob(groupId, bobGroupDid, nonce: nonce),
      "the invite to \(groupId) is stored")
    let joined = await harness.repository.acceptIncomingInvite(
      inviteId: invite.id, ourDisplayName: "David")
    try #require(joined.value == groupId)
  }

  private func applyRosterFromBob(
    _ groupId: String, _ bobGroupDid: String, _ ourGroupDid: String, _ others: GroupMember...
  ) async throws {
    try await applyRosterFromBob(groupId, bobGroupDid, ourGroupDid, others)
  }

  private func applyRosterFromBob(
    _ groupId: String, _ bobGroupDid: String, _ ourGroupDid: String, _ others: [GroupMember]
  ) async throws {
    let roster =
      [
        GroupMember(name: "Bob", groupDid: bobGroupDid),
        GroupMember(name: "David", groupDid: ourGroupDid),
      ] + others
    _ = try groupSuccess(
      await harness.repository.updateGroupMembers(
        groupId: groupId, senderGroupDid: bobGroupDid, members: roster))
  }

  /// An accept for the invite we sent into `groupId` under `nonce`.
  private func acceptOurInvite(
    _ groupId: String, _ nonce: String, _ accepterGroupDid: String, _ name: String
  ) async -> AppResult<GroupInviteAcceptOutcome> {
    do {
      let ourGroupDid = try #require(try await harness.members.getOurGroupDid(groupId: groupId))
      try await harness.invites.insertGroupInvite(
        GroupInviteRecord(
          id: "invite-\(nonce)", groupId: groupId, inviteePairwiseDid: "did:key:zInvitee-\(nonce)",
          inviterGroupDid: ourGroupDid, nonce: nonce, contactName: name, createdAt: 1_000,
          status: "PENDING"))
    } catch {
      return .error(.generalError(message: "The invite could not be stored"))
    }
    return await harness.repository.markInviteAccepted(
      nonce: nonce, accepterGroupDid: accepterGroupDid, accepterName: name)
  }

  /// The candidate queries run so far (`findAnyConversationCandidates`), Android's
  /// `CountingConversationDao.candidateQueries`.
  private var candidateQueries: Int {
    harness.testDatabase.statements.count(ConversationStore.anyConversationCandidatesSQL)
  }

  /// The reads of the other conversations' participants so far
  /// (`getParticipantsOfOtherConversations`), Android's `CountingConversationDao.participantScans`.
  private var participantScans: Int {
    harness.testDatabase.statements.count(ConversationStore.participantsOfOtherConversationsSQL)
  }

  private func groupOf(_ groupDid: String) async throws -> String? {
    try await harness.repository.findGroupIdByMemberDid(groupDid)
  }

  private func participantDids(_ groupId: String) async throws -> Set<String> {
    let record = try #require(
      try await harness.conversations.getConversationById(groupId),
      "group conversation \(groupId) exists")
    return Set(ConversationMapper.toDomainModel(record).participants.map(\.userId))
  }
}
