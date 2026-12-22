import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// The inviter's side of `docs/protocols/groups.md`, "Creating and joining", replayed through the
/// real inbound group handler against a real database. Ported from nyx-android's
/// `GroupRepositoryImplKnownMemberAcceptTest`.
///
/// We are Carol. We joined G1 through Bob, Bob's roster told us about David, who joined through
/// Bob too, and we then invited David ourselves over our pairwise chat with him. David's device is
/// already in the group, so it answers with `group-invite-accept` from the group DID it already
/// has there. That accept marks our invite ACCEPTED and records which group DID the contact we
/// invited answered from (`group_invites.accepter_group_did`). It changes nothing else: David's
/// member row stays exactly as the roster wrote it, whatever name the accept carries, and the group
/// has not changed, so nobody is owed a roster.
///
/// The accept counts only as a normal accept would: from a sender Navia authenticated, with the
/// nonce of a pending invite of ours to that group. It links only the contact it names, and a group
/// DID is linked to one contact only.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplKnownMemberAcceptTests {
  static let g1 = "group-uuid-1"
  static let g2 = "group-uuid-2"
  static let ourPairwiseDid = "did:key:zOurPairwise000000000"
  static let bobPairwiseDid = "did:key:zBobPairwise000000000"
  static let davidPairwiseDid = "did:key:zDavidPairwise00000000"
  static let erinPairwiseDid = "did:key:zErinPairwise00000000"
  static let malloryPairwiseDid = "did:key:zMalloryPairwise000000"

  // David's and Erin's DIDs in their own chats with Mallory, which we never invited
  static let davidDidAtMallory = "did:key:zDavidAtMallory0000000"
  static let erinDidAtMallory = "did:key:zErinAtMallory00000000"
  static let ourG1Did = "did:key:zOurGroupDidG10000000"
  static let bobG1Did = "did:key:zBobGroupDidG10000000"
  static let davidG1Did = "did:key:zDavidGroupDidG1000000"
  static let erinG1Did = "did:key:zErinGroupDidG10000000"

  let harness: GroupHarness

  init() async throws {
    harness = try GroupHarness()
    harness.navia.mint(Self.ourG1Did)
    // The roster is packed through NaviaManager
    harness.navia.answerPacks { _ in "packed-roster" }
    // Bob, David, Erin and Mallory are contacts: the pairwise chats invites travel over
    for (id, did, name) in [
      ("direct-bob", Self.bobPairwiseDid, "Bob"), ("direct-david", Self.davidPairwiseDid, "David"),
      ("direct-erin", Self.erinPairwiseDid, "Erin"),
      ("direct-mallory", Self.malloryPairwiseDid, "Mallory"),
    ] {
      try await harness.conversations.insertConversation(
        directConversation(
          id, ourDid: Self.ourPairwiseDid, peerDid: did, peerName: name, ourName: "Carol"))
    }
    // We joined G1 through Bob, and his roster told us about David
    try await joinG1ThroughBob()
    try #require(
      try await harness.handle(
        rosterFrame([("Bob", Self.bobG1Did), ("Carol", Self.ourG1Did), ("David", Self.davidG1Did)])
      ))
    try #require(
      try await harness.members.getMember(groupId: Self.g1, groupDid: Self.davidG1Did) != nil,
      "David is a member we know")
  }

  // MARK: - An accept from a member we know

  @Test(
    "should mark our invite accepted and link the contact to the member's group DID, leaving the member as is and sending no roster"
  )
  func linksAKnownMember() async throws {
    // Given we invited David, whom the group already lists
    let nonce = try await inviteContact(Self.davidPairwiseDid, "David")
    let davidBefore = try await harness.members.getMember(
      groupId: Self.g1, groupDid: Self.davidG1Did)
    let conversationBefore = try await harness.conversations.getConversationById(Self.g1)
    harness.clearCalls()

    // When his device answers from the group DID it already has, under a name of its own
    #expect(
      try await harness.handle(
        acceptFrame(
          from: Self.davidG1Did, nonce: nonce, name: "Dave", invitee: Self.davidPairwiseDid)))

    // Then our invite is accepted and names the group DID he answered from
    let invite = try await outgoingInvite(Self.davidPairwiseDid)
    #expect(invite.status == "ACCEPTED")
    #expect(invite.accepterGroupDid == Self.davidG1Did)

    // And his member row is exactly the one the roster wrote, and the conversation is untouched
    #expect(
      try await harness.members.getMember(groupId: Self.g1, groupDid: Self.davidG1Did)
        == davidBefore)
    #expect(try await harness.conversations.getConversationById(Self.g1) == conversationBefore)

    // And no roster is queued or sent: the group has not changed
    #expect(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.g1).isEmpty)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.repositoryPacks.isEmpty)
    #expect(harness.sentMessages.isEmpty)

    // And the picker keeps not offering him: he is a current member it can tie to him now
    #expect(
      try await harness.repository.getInviteStanding(groupId: Self.g1).memberPairwiseDids
        .contains(Self.davidPairwiseDid))
  }

  @Test("should drop an accept from a member we know whose nonce is not one of ours")
  func dropsAnAcceptWithAForeignNonce() async throws {
    // Given we invited David
    _ = try await inviteContact(Self.davidPairwiseDid, "David")

    // When a member we know answers with a nonce we never sent
    #expect(
      try await harness.handle(
        acceptFrame(
          from: Self.davidG1Did, nonce: "nonce-never-sent", name: "Dave",
          invitee: Self.davidPairwiseDid)))

    // Then nothing changes
    try await expectUnanswered(Self.davidPairwiseDid)
  }

  @Test("should drop an accept from a member we know that names another group")
  func dropsAnAcceptForAnotherGroup() async throws {
    // Given we invited David into G1
    let nonce = try await inviteContact(Self.davidPairwiseDid, "David")

    // When the accept carries that nonce for another group
    #expect(
      try await harness.handle(
        acceptFrame(
          from: Self.davidG1Did, nonce: nonce, name: "Dave", invitee: Self.davidPairwiseDid,
          groupId: Self.g2)))

    // Then nothing changes
    try await expectUnanswered(Self.davidPairwiseDid)
  }

  // MARK: - Links: one contact per group DID

  @Test(
    "should not link or rename a member we know as another contact who answers the invite we sent to David"
  )
  func linksNoMemberKnownAsAnotherContact() async throws {
    // Given we invited David, and Bob, whom we know as our Bob contact from his invite to us,
    // answers that invite from his group DID, even naming David's pairwise DID as the invitee
    let nonce = try await inviteContact(Self.davidPairwiseDid, "David")
    let bobBefore = try await harness.members.getMember(groupId: Self.g1, groupDid: Self.bobG1Did)
    let davidBefore = try await harness.members.getMember(
      groupId: Self.g1, groupDid: Self.davidG1Did)
    harness.clearCalls()

    // When
    #expect(
      try await harness.handle(
        acceptFrame(
          from: Self.bobG1Did, nonce: nonce, name: "David", invitee: Self.davidPairwiseDid)))

    // Then the invite is accepted, as any accept from a member marks it, but links nobody
    let invite = try await outgoingInvite(Self.davidPairwiseDid)
    #expect(invite.status == "ACCEPTED")
    #expect(invite.accepterGroupDid == nil)

    // And neither member is renamed or rewritten, and no roster goes out
    #expect(
      try await harness.members.getMember(groupId: Self.g1, groupDid: Self.bobG1Did) == bobBefore)
    #expect(
      try await harness.members.getMember(groupId: Self.g1, groupDid: Self.davidG1Did)
        == davidBefore)
    #expect(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.g1).isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("should not link a group DID that already answered for another contact")
  func linksNoGroupDidTwice() async throws {
    // Given David's device answered our invite to David, and we invited Erin too
    let davidNonce = try await inviteContact(Self.davidPairwiseDid, "David")
    #expect(
      try await harness.handle(
        acceptFrame(
          from: Self.davidG1Did, nonce: davidNonce, name: "Dave", invitee: Self.davidPairwiseDid)))
    let erinNonce = try await inviteContact(Self.erinPairwiseDid, "Erin")
    let davidBefore = try await harness.members.getMember(
      groupId: Self.g1, groupDid: Self.davidG1Did)

    // When the same group DID answers the invite we sent to Erin, naming Erin's pairwise DID
    #expect(
      try await harness.handle(
        acceptFrame(
          from: Self.davidG1Did, nonce: erinNonce, name: "Erin", invitee: Self.erinPairwiseDid)))

    // Then Erin's invite is accepted but linked to nobody, and David's link stays as it was
    let erinInvite = try await outgoingInvite(Self.erinPairwiseDid)
    #expect(erinInvite.status == "ACCEPTED")
    #expect(erinInvite.accepterGroupDid == nil)
    #expect(try await outgoingInvite(Self.davidPairwiseDid).accepterGroupDid == Self.davidG1Did)
    #expect(
      try await harness.members.getMember(groupId: Self.g1, groupDid: Self.davidG1Did)
        == davidBefore)
  }

  // MARK: - The contact an accept names

  @Test("should name the contact our invite goes to as its invitee")
  func invitesNameTheirInvitee() async throws {
    // Given
    harness.clearCalls()

    // When we invite David
    _ = try await inviteContact(Self.davidPairwiseDid, "David")

    // Then the invite says whom it is for, so a member's device answers it only as David
    let packs = harness.repositoryPacks.filter { $0.to == Self.davidPairwiseDid }
    try #require(packs.count == 1)
    let invite = try packedJSON(packs[0].message)
    #expect(invite.optString("type") == DIDCommType.groupInvite.rawValue)
    #expect(invite.optJSONObject("body")?.optString("invitee") == Self.davidPairwiseDid)
  }

  @Test(
    "should settle but link nobody when a member answers the invite we sent to another contact")
  func settlesARelayedInviteAnsweredByAMember() async throws {
    // Given we invited Mallory, a contact outside the group, and she relayed that invite to David,
    // whose device answers it from his group DID and names his DID in his chat with her
    let malloryNonce = try await inviteContact(Self.malloryPairwiseDid, "Mallory")
    let davidBefore = try await harness.members.getMember(
      groupId: Self.g1, groupDid: Self.davidG1Did)
    harness.clearCalls()

    // When
    #expect(
      try await harness.handle(
        acceptFrame(
          from: Self.davidG1Did, nonce: malloryNonce, name: "Dave",
          invitee: Self.davidDidAtMallory)))

    // Then Mallory's invite is accepted, as any accept from a member marks it, but links nobody
    let malloryInvite = try await outgoingInvite(Self.malloryPairwiseDid)
    #expect(malloryInvite.status == "ACCEPTED")
    #expect(malloryInvite.accepterGroupDid == nil)

    // And David is left as he was, and no roster goes out
    #expect(
      try await harness.members.getMember(groupId: Self.g1, groupDid: Self.davidG1Did)
        == davidBefore)
    #expect(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.g1).isEmpty)
    #expect(harness.sentMessages.isEmpty)

    // And once we invite David himself, his answer links him: the relayed accept left no link
    // behind for it to contradict
    let davidNonce = try await inviteContact(Self.davidPairwiseDid, "David")
    #expect(
      try await harness.handle(
        acceptFrame(
          from: Self.davidG1Did, nonce: davidNonce, name: "Dave", invitee: Self.davidPairwiseDid)))
    #expect(try await outgoingInvite(Self.davidPairwiseDid).accepterGroupDid == Self.davidG1Did)
  }

  @Test(
    "should add but link nobody when a new member accepts the invite we sent to another contact")
  func addsButLinksNobodyForARelayedInvite() async throws {
    // Given we invited Mallory, and she relayed that invite to Erin
    let malloryNonce = try await inviteContact(Self.malloryPairwiseDid, "Mallory")

    // When Erin accepts it from the group DID she just made, naming her DID in her chat with
    // Mallory
    #expect(
      try await harness.handle(
        acceptFrame(
          from: Self.erinG1Did, nonce: malloryNonce, name: "Erin", invitee: Self.erinDidAtMallory)))

    // Then she joins as before, but Mallory's invite links nobody
    #expect(
      try await harness.members.getMember(groupId: Self.g1, groupDid: Self.erinG1Did)?.displayName
        == "Erin")
    let malloryInvite = try await outgoingInvite(Self.malloryPairwiseDid)
    #expect(malloryInvite.status == "ACCEPTED")
    #expect(malloryInvite.accepterGroupDid == nil)
  }

  @Test(
    "should settle but link nobody when the accept names no contact, as an older client sends it")
  func settlesAnAcceptNamingNoContact() async throws {
    // Given we invited David, whom the group lists, and Erin, who is not in it yet
    let davidNonce = try await inviteContact(Self.davidPairwiseDid, "David")
    let erinNonce = try await inviteContact(Self.erinPairwiseDid, "Erin")

    // When both answer without an invitee
    #expect(
      try await harness.handle(
        acceptFrame(from: Self.davidG1Did, nonce: davidNonce, name: "Dave", invitee: nil)))
    #expect(
      try await harness.handle(
        acceptFrame(from: Self.erinG1Did, nonce: erinNonce, name: "Erin", invitee: nil)))

    // Then both invites are accepted and Erin joins, as before, but neither invite links a group
    // DID
    for pairwiseDid in [Self.davidPairwiseDid, Self.erinPairwiseDid] {
      let invite = try await outgoingInvite(pairwiseDid)
      #expect(invite.status == "ACCEPTED", "invite to \(pairwiseDid)")
      #expect(invite.accepterGroupDid == nil, "invite to \(pairwiseDid)")
    }
    #expect(
      try await harness.members.getMember(groupId: Self.g1, groupDid: Self.erinG1Did)?.displayName
        == "Erin")
  }

  // MARK: - A new member, as before

  @Test("should add, link and announce a new member who accepts our invite")
  func addsLinksAndAnnouncesANewMember() async throws {
    // Given we invited Erin, who is not in the group yet
    let nonce = try await inviteContact(Self.erinPairwiseDid, "Erin")
    harness.clearCalls()

    // When she accepts from the group DID she just made
    #expect(
      try await harness.handle(
        acceptFrame(from: Self.erinG1Did, nonce: nonce, name: "Erin", invitee: Self.erinPairwiseDid)
      ))

    // Then she is a member under her name, and our invite is accepted and linked to her DID
    #expect(
      try await harness.members.getMember(groupId: Self.g1, groupDid: Self.erinG1Did)?.displayName
        == "Erin")
    let invite = try await outgoingInvite(Self.erinPairwiseDid)
    #expect(invite.status == "ACCEPTED")
    #expect(invite.accepterGroupDid == Self.erinG1Did)

    // And every other member gets the roster naming her, and nobody is left queued
    let packs = harness.navia.packs
    for recipient in [Self.bobG1Did, Self.davidG1Did, Self.erinG1Did] {
      #expect(
        packs.contains { $0.from == Self.ourG1Did && $0.to == recipient }, "roster to \(recipient)")
    }
    #expect(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.g1).isEmpty)
  }

  // MARK: - Helpers

  /// Bob's invite to G1 arrives and the user accepts it in the modal, as "Carol".
  private func joinG1ThroughBob() async throws {
    try #require(
      try await harness.handle(
        inviteFrame(from: Self.bobPairwiseDid, inviterGroupDid: Self.bobG1Did, nonce: "nonce-bob-1")
      ))
    let stored = try #require(
      try await harness.invites.findIncomingInvite(nonce: "nonce-bob-1", groupId: Self.g1),
      "Bob's invite to G1 is stored")
    let joined = await harness.repository.acceptIncomingInvite(
      inviteId: stored.id, ourDisplayName: "Carol")
    try #require(joined.value == Self.g1)
  }

  /// Sends our invite to G1 over the pairwise chat with `pairwiseDid`, and returns its nonce.
  private func inviteContact(_ pairwiseDid: String, _ name: String) async throws -> String {
    _ = try groupSuccess(
      await harness.repository.sendGroupInvite(
        groupId: Self.g1, contactPairwiseDid: pairwiseDid, contactName: name))
    return try await outgoingInvite(pairwiseDid).nonce
  }

  private func outgoingInvite(_ pairwiseDid: String) async throws -> GroupInviteRecord {
    let invites = try await harness.invites.getAllInvitesForGroup(groupId: Self.g1)
      .filter { $0.inviteePairwiseDid == pairwiseDid }
    try #require(invites.count == 1)
    return invites[0]
  }

  /// Our invite to `pairwiseDid` is still PENDING and linked to nobody, and nothing went out.
  private func expectUnanswered(_ pairwiseDid: String) async throws {
    let invite = try await outgoingInvite(pairwiseDid)
    #expect(invite.status == "PENDING")
    #expect(invite.accepterGroupDid == nil)
    #expect(try await harness.rosterOutbox.getQueuedRecipients(groupId: Self.g1).isEmpty)
    #expect(harness.navia.packs.isEmpty)
  }

  private func inviteFrame(from: String, inviterGroupDid: String, nonce: String) -> String {
    groupFrame(
      .groupInvite, id: "invite-\(nonce)", from: from, to: [Self.ourPairwiseDid],
      body: jsonObject([
        "group_id": Self.g1, "did": inviterGroupDid, "nonce": nonce, "group_name": "Projekat",
        "inviter_name": "Bob",
      ]))
  }

  private func rosterFrame(_ members: [(name: String, did: String)]) -> String {
    var body = jsonObject(["group_id": Self.g1])
    body.put("members", rosterMembers(members))
    return groupFrame(
      .groupMembers, id: "roster-1", from: Self.bobG1Did, to: [Self.ourG1Did], body: body)
  }

  /// An accept frame naming `invitee` as the accepter's pairwise DID with us; nil leaves it out,
  /// as an older client does.
  private func acceptFrame(
    from: String, nonce: String, name: String, invitee: String?, groupId: String = Self.g1
  ) -> String {
    var body = jsonObject(["group_id": groupId, "nonce": nonce, "name": name])
    if let invitee { body.put("invitee", invitee) }
    return groupFrame(
      .groupInviteAccept, id: "accept-\(from)-\(nonce)", from: from, to: [Self.ourG1Did],
      body: body)
  }
}
