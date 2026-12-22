import Foundation
import GRDB
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// The port of nyx-android's `GroupInviteDaoTest`, on a real database: the SQL behind the
/// link between a contact we invited and the group DID that answered (`docs/protocols/groups.md`,
/// "Creating and joining"). The link is written once, and a link that would contradict one this
/// device already holds for the group is recognised from both invite tables, in both directions.
///
/// The tests after the port cover the methods `GroupInviteDaoTest` does not: the REPLACE inserts,
/// Room's `@Update` and `@Delete`, the status writes, and the incoming invites' reads and stream.
@Suite(.timeLimit(.minutes(1)))
struct GroupInviteStoreTests {
  private static let g1 = "group-uuid-1"
  private static let g2 = "group-uuid-2"
  private static let bobPairwiseDid = "did:key:zBobPairwise000000000"
  private static let davidPairwiseDid = "did:key:zDavidPairwise00000000"
  private static let erinPairwiseDid = "did:key:zErinPairwise00000000"
  private static let bobG1Did = "did:key:zBobGroupDidG10000000"
  private static let davidG1Did = "did:key:zDavidGroupDidG1000000"
  private static let davidOtherDid = "did:key:zDavidOtherGroupDid000"
  private static let davidOldestDid = "did:key:zDavidOldestGroupDid00"

  private let directory: TestDirectory
  private let database: NyxDatabase
  private let inviteStore: GroupInviteStore
  private let memberStore: GroupMemberStore

  init() throws {
    directory = try TestDirectory()
    database = try openDatabase(in: directory)
    inviteStore = GroupInviteStore(database: database)
    memberStore = GroupMemberStore(database: database)
  }

  // MARK: - recordAccepterGroupDid

  @Test("should record the accepter of an invite once and keep the first")
  func recordsTheAccepterOnce() async throws {
    // Given
    try await inviteStore.insertGroupInvite(outgoing("i1", Self.g1, Self.davidPairwiseDid))

    // When
    let first = try await inviteStore.recordAccepterGroupDid(
      nonce: "nonce-i1", accepterGroupDid: Self.davidG1Did)
    let second = try await inviteStore.recordAccepterGroupDid(
      nonce: "nonce-i1", accepterGroupDid: Self.bobG1Did)

    // Then
    #expect(first == 1)
    #expect(second == 0)
    #expect(
      try await inviteStore.findInviteByNonce("nonce-i1")?.accepterGroupDid == Self.davidG1Did)
  }

  @Test("should record nothing for a nonce we never sent")
  func recordsNothingForAnUnknownNonce() async throws {
    // Given
    try await inviteStore.insertGroupInvite(outgoing("i1", Self.g1, Self.davidPairwiseDid))

    // When
    let written = try await inviteStore.recordAccepterGroupDid(
      nonce: "nonce-unknown", accepterGroupDid: Self.davidG1Did)

    // Then
    #expect(written == 0)
    #expect(try await inviteStore.findInviteByNonce("nonce-i1")?.accepterGroupDid == nil)
  }

  // MARK: - isLinkContradicted

  @Test("should find no contradiction for a link nothing else speaks to")
  func noContradictionForAnUnspokenLink() async throws {
    // Given an unanswered invite to David, and an invite to us from Bob
    try await inviteStore.insertGroupInvite(outgoing("i1", Self.g1, Self.davidPairwiseDid))
    try await inviteStore.insertIncomingInvite(
      incoming("r1", Self.g1, Self.bobPairwiseDid, Self.bobG1Did))

    // Then
    #expect(!(try await contradicted(Self.g1, Self.davidPairwiseDid, Self.davidG1Did)))
  }

  @Test("should find no contradiction in the links that agree with it")
  func noContradictionInAgreeingLinks() async throws {
    // Given David's own invite to us names the same group DID, and an earlier invite of ours to
    // him was answered from it
    try await inviteStore.insertIncomingInvite(
      incoming("r1", Self.g1, Self.davidPairwiseDid, Self.davidG1Did))
    try await inviteStore.insertGroupInvite(
      outgoing(
        "i1", Self.g1, Self.davidPairwiseDid, status: "REJECTED", accepter: Self.davidG1Did))

    // Then
    #expect(!(try await contradicted(Self.g1, Self.davidPairwiseDid, Self.davidG1Did)))
  }

  @Test("should find a group DID that answered our invite to another contact")
  func findsAGroupDidThatAnsweredForAnotherContact() async throws {
    // Given David's group DID answered the invite we sent to Erin
    try await inviteStore.insertGroupInvite(
      outgoing("i1", Self.g1, Self.erinPairwiseDid, status: "ACCEPTED", accepter: Self.davidG1Did))

    // Then
    #expect(try await contradicted(Self.g1, Self.davidPairwiseDid, Self.davidG1Did))
  }

  @Test("should find a contact whose invite of ours another group DID answered")
  func findsAContactAnsweredFromAnotherGroupDid() async throws {
    // Given an invite of ours to David was answered from another group DID
    try await inviteStore.insertGroupInvite(
      outgoing(
        "i1", Self.g1, Self.davidPairwiseDid, status: "ACCEPTED", accepter: Self.davidOtherDid))

    // Then
    #expect(try await contradicted(Self.g1, Self.davidPairwiseDid, Self.davidG1Did))
  }

  @Test("should find a group DID another contact's invite to us named as theirs")
  func findsAGroupDidAnotherContactNamed() async throws {
    // Given Bob's invite to us named the group DID now answering for David
    try await inviteStore.insertIncomingInvite(
      incoming("r1", Self.g1, Self.bobPairwiseDid, Self.bobG1Did, status: "ACCEPTED"))

    // Then
    #expect(try await contradicted(Self.g1, Self.davidPairwiseDid, Self.bobG1Did))
  }

  @Test("should find a contact whose invite to us named another group DID")
  func findsAContactWhoseInviteNamedAnotherGroupDid() async throws {
    // Given David's invite to us named another group DID, and was rejected
    try await inviteStore.insertIncomingInvite(
      incoming("r1", Self.g1, Self.davidPairwiseDid, Self.davidOtherDid, status: "REJECTED"))

    // Then
    #expect(try await contradicted(Self.g1, Self.davidPairwiseDid, Self.davidG1Did))
  }

  @Test("should not count a group DID of the contact's whose membership ended in the group")
  func endedMembershipsInTheGroupDoNotCount() async throws {
    // Given an invite of ours to David was answered from a group DID that has since left, and
    // David's own invite to us named a group DID that was removed
    try await inviteStore.insertGroupInvite(
      outgoing(
        "i1", Self.g1, Self.davidPairwiseDid, status: "ACCEPTED", accepter: Self.davidOtherDid))
    try await inviteStore.insertIncomingInvite(
      incoming("r1", Self.g1, Self.davidPairwiseDid, Self.davidOldestDid, status: "ACCEPTED"))
    try await memberStore.insertMember(tombstone(Self.g1, Self.davidOtherDid, reason: "LEFT"))
    try await memberStore.insertMember(tombstone(Self.g1, Self.davidOldestDid, reason: "REMOVED"))

    // Then his new group DID, after an invite to join again, links
    #expect(!(try await contradicted(Self.g1, Self.davidPairwiseDid, Self.davidG1Did)))
  }

  @Test(
    "should still count a group DID of the contact's that is a current member, or ended in another group"
  )
  func currentOrElsewhereEndedMembershipsCount() async throws {
    // Given an invite of ours to David was answered from a group DID that is still a member, and
    // one of Erin's was answered from a group DID that left another group only
    try await inviteStore.insertGroupInvite(
      outgoing(
        "i1", Self.g1, Self.davidPairwiseDid, status: "ACCEPTED", accepter: Self.davidOtherDid))
    try await memberStore.insertMember(tombstone(Self.g1, Self.davidOtherDid, reason: nil))
    try await inviteStore.insertGroupInvite(
      outgoing(
        "i2", Self.g1, Self.erinPairwiseDid, status: "ACCEPTED", accepter: Self.davidOldestDid))
    try await memberStore.insertMember(tombstone(Self.g2, Self.davidOldestDid, reason: "LEFT"))

    // Then
    #expect(try await contradicted(Self.g1, Self.davidPairwiseDid, Self.davidG1Did))
    #expect(try await contradicted(Self.g1, Self.erinPairwiseDid, Self.davidG1Did))
  }

  @Test("should still count a group DID that ended in the group answering for another contact")
  func anEndedGroupDidStillAnswersForItsContactAlone() async throws {
    // Given David's old group DID answered our invite to him and has left since
    try await inviteStore.insertGroupInvite(
      outgoing(
        "i1", Self.g1, Self.davidPairwiseDid, status: "ACCEPTED", accepter: Self.davidOtherDid))
    try await memberStore.insertMember(tombstone(Self.g1, Self.davidOtherDid, reason: "LEFT"))

    // Then that DID still answers for David alone
    #expect(try await contradicted(Self.g1, Self.erinPairwiseDid, Self.davidOtherDid))
  }

  // MARK: - getAcceptedIncomingInvites

  @Test("should list the accepted invites to the group asked about only")
  func listsTheAcceptedInvitesOfTheGroup() async throws {
    // Given accepted, pending and rejected invites to G1, and an accepted one to G2
    try await inviteStore.insertIncomingInvite(
      incoming("r1", Self.g1, Self.bobPairwiseDid, Self.bobG1Did, status: "ACCEPTED"))
    try await inviteStore.insertIncomingInvite(
      incoming("r2", Self.g1, Self.davidPairwiseDid, Self.davidG1Did, status: "PENDING"))
    try await inviteStore.insertIncomingInvite(
      incoming("r3", Self.g1, Self.erinPairwiseDid, Self.davidOtherDid, status: "REJECTED"))
    try await inviteStore.insertIncomingInvite(
      incoming("r4", Self.g2, Self.erinPairwiseDid, Self.davidOldestDid, status: "ACCEPTED"))

    // Then
    let accepted = try await inviteStore.getAcceptedIncomingInvites(groupId: Self.g1)
    #expect(accepted.map(\.inviterPairwiseDid) == [Self.bobPairwiseDid])
    #expect(accepted.map(\.inviterGroupDid) == [Self.bobG1Did])
  }

  @Test("should look at the links of the group asked about only")
  func looksAtTheGroupAskedAboutOnly() async throws {
    // Given contradicting links that all belong to another group
    try await inviteStore.insertGroupInvite(
      outgoing("i1", Self.g2, Self.erinPairwiseDid, status: "ACCEPTED", accepter: Self.davidG1Did))
    try await inviteStore.insertIncomingInvite(
      incoming("r1", Self.g2, Self.bobPairwiseDid, Self.davidG1Did))

    // Then
    #expect(!(try await contradicted(Self.g1, Self.davidPairwiseDid, Self.davidG1Did)))
  }

  // MARK: - The methods GroupInviteDaoTest does not cover

  @Test("insertGroupInvite replaces the row with its id, and the row with its nonce")
  func insertGroupInviteReplaces() async throws {
    try await inviteStore.insertGroupInvite(
      outgoing("i1", Self.g1, Self.davidPairwiseDid, accepter: Self.davidG1Did))
    try await inviteStore.insertGroupInvite(outgoing("i2", Self.g1, Self.erinPairwiseDid))

    // The same id: the whole row is the new one, its accepter gone
    try await inviteStore.insertGroupInvite(
      outgoing("i1", Self.g1, Self.davidPairwiseDid, status: "EXPIRED"))
    // Another id with i2's nonce: i2's row goes
    var taking = outgoing("i3", Self.g1, Self.bobPairwiseDid)
    taking.nonce = "nonce-i2"
    try await inviteStore.insertGroupInvite(taking)

    let invites = try await inviteStore.getAllInvitesForGroup(groupId: Self.g1)
    #expect(invites.map(\.id).sorted() == ["i1", "i3"])
    #expect(invites.first { $0.id == "i1" }?.status == "EXPIRED")
    #expect(invites.first { $0.id == "i1" }?.accepterGroupDid == nil)
  }

  @Test("insertGroupInvites writes every invite, each replacing as one insert does")
  func insertGroupInvites() async throws {
    try await inviteStore.insertGroupInvite(outgoing("i1", Self.g1, Self.davidPairwiseDid))

    try await inviteStore.insertGroupInvites([
      outgoing("i1", Self.g1, Self.davidPairwiseDid, status: "ACCEPTED"),
      outgoing("i2", Self.g1, Self.erinPairwiseDid),
    ])

    let invites = try await inviteStore.getAllInvitesForGroup(groupId: Self.g1)
    #expect(invites.map(\.id).sorted() == ["i1", "i2"])
    #expect(invites.first { $0.id == "i1" }?.status == "ACCEPTED")
  }

  @Test("the pending and all-invites reads give the group's invites, newest first")
  func outgoingReadsOrderNewestFirst() async throws {
    try await inviteStore.insertGroupInvites([
      outgoing("i1", Self.g1, Self.davidPairwiseDid, createdAt: 1_000),
      outgoing("i2", Self.g1, Self.erinPairwiseDid, status: "ACCEPTED", createdAt: 3_000),
      outgoing("i3", Self.g1, Self.bobPairwiseDid, createdAt: 2_000),
      outgoing("i4", Self.g2, Self.bobPairwiseDid, createdAt: 4_000),
    ])

    #expect(
      try await inviteStore.getPendingInvitesForGroup(groupId: Self.g1).map(\.id) == ["i3", "i1"])
    #expect(
      try await inviteStore.getAllInvitesForGroup(groupId: Self.g1).map(\.id) == [
        "i2", "i3", "i1",
      ])
  }

  @Test("findAnswerableInvite finds a PENDING or CANCELLED invite of the group named only")
  func findAnswerableInvite() async throws {
    let statuses = ["PENDING", "CANCELLED", "ACCEPTED", "REJECTED", "EXPIRED"]
    for (index, status) in statuses.enumerated() {
      try await inviteStore.insertGroupInvite(
        outgoing("i\(index)", Self.g1, Self.davidPairwiseDid, status: status))
    }

    var answerable: [String] = []
    for index in statuses.indices {
      if try await inviteStore.findAnswerableInvite(nonce: "nonce-i\(index)", groupId: Self.g1)
        != nil
      {
        answerable.append(statuses[index])
      }
    }

    #expect(answerable == ["PENDING", "CANCELLED"])
    #expect(try await inviteStore.findAnswerableInvite(nonce: "nonce-i0", groupId: Self.g2) == nil)
  }

  @Test("updateInviteStatusByNonce sets the status of the invite named only")
  func statusByNonce() async throws {
    try await inviteStore.insertGroupInvite(outgoing("i1", Self.g1, Self.davidPairwiseDid))
    try await inviteStore.insertGroupInvite(outgoing("i2", Self.g1, Self.erinPairwiseDid))

    try await inviteStore.updateInviteStatusByNonce(nonce: "nonce-i2", status: "ACCEPTED")

    #expect(try await inviteStore.findInviteByNonce("nonce-i1")?.status == "PENDING")
    #expect(try await inviteStore.findInviteByNonce("nonce-i2")?.status == "ACCEPTED")
  }

  @Test("cancelPendingInvitesForGroup cancels the group's pending invites only")
  func cancelPendingInvitesForGroup() async throws {
    try await inviteStore.insertGroupInvites([
      outgoing("i1", Self.g1, Self.davidPairwiseDid),
      outgoing("i2", Self.g1, Self.erinPairwiseDid, status: "ACCEPTED"),
      outgoing("i3", Self.g2, Self.bobPairwiseDid),
    ])

    try await inviteStore.cancelPendingInvitesForGroup(groupId: Self.g1)

    #expect(try await inviteStore.findInviteByNonce("nonce-i1")?.status == "CANCELLED")
    #expect(try await inviteStore.findInviteByNonce("nonce-i2")?.status == "ACCEPTED")
    #expect(try await inviteStore.findInviteByNonce("nonce-i3")?.status == "PENDING")
  }

  @Test("deleteInvitesForGroup deletes the invites of the group named only")
  func deleteInvitesForGroup() async throws {
    try await inviteStore.insertGroupInvites([
      outgoing("i1", Self.g1, Self.davidPairwiseDid),
      outgoing("i2", Self.g2, Self.erinPairwiseDid),
      outgoing("i3", Self.g2, Self.bobPairwiseDid, status: "ACCEPTED"),
    ])

    try await inviteStore.deleteInvitesForGroup(groupId: Self.g1)

    #expect(try await inviteStore.getAllInvitesForGroup(groupId: Self.g1) == [])
    #expect(
      try await inviteStore.getAllInvitesForGroup(groupId: Self.g2).map(\.id).sorted() == [
        "i2", "i3",
      ])
  }

  @Test("insertIncomingInvite replaces the row with its id")
  func incomingReplace() async throws {
    try await inviteStore.insertIncomingInvite(
      incoming("r1", Self.g1, Self.bobPairwiseDid, Self.bobG1Did, groupName: "Team"))

    var replaced = incoming(
      "r1", Self.g1, Self.bobPairwiseDid, Self.bobG1Did, status: "ACCEPTED", groupName: "Crew")
    replaced.adminDid = Self.bobG1Did
    try await inviteStore.insertIncomingInvite(replaced)
    #expect(try await inviteStore.getIncomingInviteById("r1") == replaced)
  }

  @Test("deleteIncomingInvitesForGroup deletes the invites of the group named only")
  func incomingDeletes() async throws {
    try await inviteStore.insertIncomingInvite(
      incoming("r1", Self.g1, Self.bobPairwiseDid, Self.bobG1Did))
    try await inviteStore.insertIncomingInvite(
      incoming("r2", Self.g1, Self.davidPairwiseDid, Self.davidG1Did))
    try await inviteStore.insertIncomingInvite(
      incoming("r3", Self.g2, Self.davidPairwiseDid, Self.davidOtherDid))

    try await inviteStore.deleteIncomingInvitesForGroup(groupId: Self.g1)
    #expect(try await inviteStore.getIncomingInviteById("r1") == nil)
    #expect(try await inviteStore.getIncomingInviteById("r2") == nil)
    #expect(try await inviteStore.getIncomingInviteById("r3") != nil)
  }

  @Test("the pending incoming reads give the pending invites, newest first")
  func pendingIncomingReads() async throws {
    try await inviteStore.insertIncomingInvite(
      incoming("r1", Self.g1, Self.bobPairwiseDid, Self.bobG1Did, receivedAt: 1_000))
    try await inviteStore.insertIncomingInvite(
      incoming("r2", Self.g2, Self.davidPairwiseDid, Self.davidG1Did, receivedAt: 3_000))
    try await inviteStore.insertIncomingInvite(
      incoming(
        "r3", Self.g2, Self.erinPairwiseDid, Self.davidOtherDid, status: "ACCEPTED",
        receivedAt: 2_000))

    #expect(
      try await inviteStore.getPendingIncomingInvitesSnapshot().map(\.id) == ["r2", "r1"])
    #expect(try await first(inviteStore.getPendingIncomingInvites())?.map(\.id) == ["r2", "r1"])
  }

  @Test("findIncomingInvite finds the invite with that nonce in that group")
  func findIncomingInvite() async throws {
    try await inviteStore.insertIncomingInvite(
      incoming("r1", Self.g1, Self.bobPairwiseDid, Self.bobG1Did))

    #expect(
      try await inviteStore.findIncomingInvite(nonce: "nonce-r1", groupId: Self.g1)?.id == "r1")
    #expect(try await inviteStore.findIncomingInvite(nonce: "nonce-r1", groupId: Self.g2) == nil)
    #expect(try await inviteStore.findIncomingInvite(nonce: "nonce-r2", groupId: Self.g1) == nil)
  }

  @Test("getPendingIncomingInvites gives the invites again as their status changes")
  func pendingIncomingStreamFollowsChanges() async throws {
    var updates = inviteStore.getPendingIncomingInvites().makeAsyncIterator()
    #expect(try await updates.next() == [])

    try await inviteStore.insertIncomingInvite(
      incoming("r1", Self.g1, Self.bobPairwiseDid, Self.bobG1Did))
    #expect(try await updates.next()?.map(\.id) == ["r1"])

    try await inviteStore.updateIncomingInviteStatus(inviteId: "r1", status: "REJECTED")
    #expect(try await updates.next() == [])
  }

  @Test("the pending incoming stream ends with the error of its query, never with an empty list")
  func pendingIncomingStreamFailsWithItsQuery() async throws {
    try await inviteStore.insertIncomingInvite(
      incoming("r1", Self.g1, Self.bobPairwiseDid, Self.bobG1Did))
    var updates = inviteStore.getPendingIncomingInvites().makeAsyncIterator()
    #expect(try await updates.next()?.count == 1)

    // A change the observation sees, after which its query can no longer run
    try await database.write { db in
      try db.execute(sql: "DELETE FROM incoming_group_invites")
      try db.execute(sql: "DROP TABLE incoming_group_invites")
    }

    await #expect(throws: DatabaseError.self) { _ = try await updates.next() }
  }

  // MARK: - Support

  private func contradicted(_ groupId: String, _ pairwiseDid: String, _ groupDid: String)
    async throws -> Bool
  {
    try await inviteStore.isLinkContradicted(
      groupId: groupId, pairwiseDid: pairwiseDid, groupDid: groupDid)
  }

  private func outgoing(
    _ id: String,
    _ groupId: String,
    _ inviteePairwiseDid: String,
    status: String = "PENDING",
    accepter: String? = nil,
    createdAt: Int64 = 1_000
  ) -> GroupInviteRecord {
    GroupInviteRecord(
      id: id, groupId: groupId, inviteePairwiseDid: inviteePairwiseDid,
      inviterGroupDid: "did:key:zOurGroupDid-\(groupId)", nonce: "nonce-\(id)",
      contactName: "Contact \(id)", createdAt: createdAt, status: status,
      accepterGroupDid: accepter)
  }

  /// A member row of `groupDid` in `groupId`: a tombstone with `reason`, or current when `reason`
  /// is nil.
  private func tombstone(_ groupId: String, _ groupDid: String, reason: String?)
    -> GroupMemberRecord
  {
    GroupMemberRecord(
      groupId: groupId, groupDid: groupDid, displayName: "Member", addedAt: 1_000,
      leftAt: reason.map { _ in 2_000 }, leftReason: reason)
  }

  private func incoming(
    _ id: String,
    _ groupId: String,
    _ inviterPairwiseDid: String,
    _ inviterGroupDid: String,
    status: String = "PENDING",
    groupName: String? = nil,
    receivedAt: Int64 = 1_000
  ) -> IncomingGroupInviteRecord {
    IncomingGroupInviteRecord(
      id: id, groupId: groupId, inviterGroupDid: inviterGroupDid,
      inviterPairwiseDid: inviterPairwiseDid, inviterName: "Inviter \(id)", groupName: groupName,
      nonce: "nonce-\(id)", receivedAt: receivedAt, status: status)
  }
}
